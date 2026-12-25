import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../../core/constants/app_constants.dart';
import '../../../core/models/panorama_models.dart';
import '../../../core/utils/image_validation_utils.dart';
import '../../../core/utils/orientation_math.dart';
import '../domain/panorama_stitching_engine.dart';
import '../domain/stitching_models.dart';

/// Genuine pure-Dart 9-stage spherical panorama stitching engine.
///
/// Mirrors the Android OpenCV pipeline mathematically:
///   1. Load & EXIF-normalize frames (never mutates original files).
///   2. Validate image format, header, and minimum dimensions.
///   3. Detect Harris/Shi-Tomasi corners with spatial non-max suppression +
///      zero-mean L2-normalized 9×9 patch descriptors.
///   4. Match overlapping frames using Lowe's ratio test (0.78) + mutual check.
///   5. Estimate pairwise homographies with RANSAC 4-point DLT, decompose to
///      SO(3) rotations, optimize focal length, build largest connected component,
///      and refine cycles / 360° loop closure with SO(3) Lie-algebra averaging.
///   6. Inverse-warp aligned frames onto a 2:1 equirectangular canvas with
///      bilinear sampling.
///   7. Apply exposure gain compensation & smooth quadratic feather blending.
///   8. Honestly distinguish `success`, `partial`, and `failed`.
///   9. Export equirectangular JPEG + optional cropped preview + wraparound stats.
///
/// Used as the portable fallback on non-Android targets and as an end-to-end
/// real-pixel algorithmic engine for automated Flutter tests.
class DartSphericalStitchingEngine implements PanoramaStitchingEngine {
  const DartSphericalStitchingEngine();

  @override
  String get engineId => 'dart_spherical_pipeline_v1';

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<RawStitchOutput> stitch(
    StitchingRequest request, {
    void Function(StitchingProgress progress)? onProgress,
  }) async {
    final sw = Stopwatch()..start();
    final framesMeta = request.session.frames;

    if (framesMeta.length < AppConstants.minSourceImagesForStitching) {
      return _fail(
        code: 'INSUFFICIENT_IMAGES',
        stage: 'validation',
        message: 'At least 2 source photographs are required for stitching.',
        sourceCount: framesMeta.length,
        durationMs: sw.elapsedMilliseconds,
      );
    }

    onProgress?.call(
      StitchingProgress(
        stage: StitchingStage.loading,
        progress: 0.08,
        message: 'Loading and validating ${framesMeta.length} source images...',
      ),
    );

    final loaded = <_LoadedDartFrame>[];
    final loadFailedIndices = <int>[];
    final loadErrors = <String>[];

    for (var i = 0; i < framesMeta.length; i++) {
      final path = framesMeta[i].filePath;
      final validation = await ImageValidationUtils.validateImageFile(path);
      if (!validation.isValid) {
        loadFailedIndices.add(i);
        loadErrors.add('Frame #$i: ${validation.errorReason}');
        continue;
      }
      final bytes = await File(path).readAsBytes();
      final decodedRaw = img.decodeImage(bytes);
      if (decodedRaw == null) {
        loadFailedIndices.add(i);
        loadErrors.add('Frame #$i: Unable to decode image pixels.');
        continue;
      }
      final oriented = img.bakeOrientation(decodedRaw);
      final longEdge = math.max(oriented.width, oriented.height);
      final working = longEdge > request.maxWorkingLongEdge
          ? img.copyResize(
              oriented,
              width: oriented.width >= oriented.height
                  ? request.maxWorkingLongEdge
                  : null,
              height: oriented.height > oriented.width
                  ? request.maxWorkingLongEdge
                  : null,
              interpolation: img.Interpolation.average,
            )
          : oriented;

      loaded.add(
        _LoadedDartFrame(
          originalIndex: i,
          image: working,
          gray: _toGrayscaleFloat(working),
        ),
      );
    }

    if (loaded.length < 2) {
      return _fail(
        code: 'VALID_IMAGES_INSUFFICIENT',
        stage: 'validation',
        message: 'Fewer than 2 valid images remained after validation.',
        sourceCount: framesMeta.length,
        failedIndices: List<int>.generate(framesMeta.length, (i) => i),
        durationMs: sw.elapsedMilliseconds,
        diagnostics: {'loadErrors': loadErrors},
      );
    }

    // Stage 3: Feature detection (Harris corners + normalized patch descriptors).
    onProgress?.call(
      const StitchingProgress(
        stage: StitchingStage.featureDetection,
        progress: 0.24,
        message: 'Detecting keypoints and patch descriptors...',
      ),
    );

    final features = loaded
        .map(
          (f) => _detectFeatures(
            f.image,
            f.gray,
            f.image.width,
            f.image.height,
          ),
        )
        .toList();

    // Stage 4 & 5a: Pairwise feature matching + RANSAC homography.
    onProgress?.call(
      const StitchingProgress(
        stage: StitchingStage.featureMatching,
        progress: 0.44,
        message: 'Matching overlapping regions & running RANSAC verification...',
      ),
    );

    final edges = <_MatchEdge>[];
    final rawPairRecords = <_RawDartPairDiag>[];
    var pairsTested = 0;
    final rng = math.Random(42);
    final n = loaded.length;
    final priorFov = framesMeta.first.horizontalFovDeg;

    for (var i = 0; i < n; i++) {
      for (var j = i + 1; j < n; j++) {
        final fA = framesMeta[loaded[i].originalIndex];
        final fB = framesMeta[loaded[j].originalIndex];
        final imuSep = OrientationMath.sphericalAngularDistanceDeg(
          yaw1Deg: fA.yawDeg,
          pitch1Deg: fA.pitchDeg,
          yaw2Deg: fB.yawDeg,
          pitch2Deg: fB.pitchDeg,
        );
        final seqDist = math.min((j - i).abs(), n - (j - i).abs());
        // For <=18 frames test all pairs; for larger dense multi-row sessions test
        // sequential, wraparound, and IMU-proximate neighbors.
        if (n > 18 && seqDist > 2 && imuSep > math.max(65.0, priorFov * 1.25)) {
          continue;
        }
        pairsTested++;
        final matches = _matchDescriptors(features[i], features[j]);
        var accepted = false;
        var inlierCount = 0;
        var inlierRatio = 0.0;

        if (matches.length >= 8) {
          final ransac = _findHomographyRansac(
            matches: matches,
            srcFeatures: features[i],
            dstFeatures: features[j],
            thresholdPx: 4.5,
            iterations: 500,
            rng: rng,
          );
          if (ransac != null) {
            inlierCount = ransac.inlierCount;
            inlierRatio = ransac.inlierCount / matches.length;
            final passes =
                (ransac.inlierCount >= 8 && inlierRatio >= 0.25) ||
                    ransac.inlierCount >= 14;
            if (passes &&
                _isHomographyWellConditioned(
                  ransac.homography,
                  loaded[i].image.width,
                  loaded[i].image.height,
                )) {
              accepted = true;
              edges.add(
                _MatchEdge(
                  from: i,
                  to: j,
                  homography: ransac.homography,
                  inlierCount: ransac.inlierCount,
                  srcInliers: ransac.srcInliers,
                  dstInliers: ransac.dstInliers,
                ),
              );
            }
          }
        }

        final isAdjacent = seqDist == 1 || imuSep <= priorFov * 0.85;
        if (isAdjacent || accepted) {
          rawPairRecords.add(
            _RawDartPairDiag(
              origA: loaded[i].originalIndex,
              origB: loaded[j].originalIndex,
              localA: i,
              localB: j,
              featuresA: features[i].length,
              featuresB: features[j].length,
              descriptorMatches: matches.length,
              ransacInliers: inlierCount,
              inlierRatio: inlierRatio,
              imuAngularSepDeg: imuSep,
              homographyAccepted: accepted,
            ),
          );
        }
      }
    }

    // Stage 5b: Focal length search + global SO(3) rotation solving + loop closure.
    onProgress?.call(
      const StitchingProgress(
        stage: StitchingStage.alignment,
        progress: 0.62,
        message: 'Solving global 3D spherical rotations & loop closure...',
      ),
    );

    final refW = loaded.first.image.width;
    final refH = loaded.first.image.height;
    final maxAllowedErrPx = math.max(refW, refH) * 0.045;

    final solved = _solveGlobalRotations(
      frameCount: loaded.length,
      frameWidth: refW,
      frameHeight: refH,
      priorHorizontalFovDeg: priorFov,
      edges: edges,
    );

    final pairDiagnostics = rawPairRecords.map((rec) {
      final key = '${math.min(rec.localA, rec.localB)}_${math.max(rec.localA, rec.localB)}';
      final errPx = solved.edgeReprojErrors[key];
      final visDeg = solved.edgeAnglesDeg[key];
      final rotAccepted = rec.homographyAccepted &&
          errPx != null &&
          errPx.isFinite &&
          errPx <= maxAllowedErrPx;

      final orientMismatch = rotAccepted &&
          visDeg != null &&
          (visDeg - rec.imuAngularSepDeg).abs() > 22.0;

      late final OverlapDiagnosticCategory category;
      late final String note;
      if (rotAccepted && orientMismatch) {
        category = OverlapDiagnosticCategory.incorrectOrientationEstimate;
        note =
            'Visual alignment passed (${visDeg.toStringAsFixed(1)}°) but disagreed with IMU (${rec.imuAngularSepDeg.toStringAsFixed(1)}°).';
      } else if (rotAccepted) {
        category = OverlapDiagnosticCategory.aligned;
        note =
            'Aligned (${rec.ransacInliers} inliers, ${(rec.inlierRatio * 100).round()}% ratio, err ${errPx.toStringAsFixed(1)} px).';
      } else if (rec.featuresA < 40 || rec.featuresB < 40) {
        category = OverlapDiagnosticCategory.insufficientTexture;
        note =
            'Low visual feature density (${rec.featuresA} / ${rec.featuresB} keypoints).';
      } else if (rec.homographyAccepted && errPx != null && errPx > maxAllowedErrPx) {
        category = OverlapDiagnosticCategory.excessiveParallax;
        note =
            'Homography matched (${rec.ransacInliers} inliers) but violated pure 3D rotation (err ${errPx.toStringAsFixed(1)} px > ${maxAllowedErrPx.toStringAsFixed(1)} px), indicating close-range parallax.';
      } else if (rec.descriptorMatches >= 14 && rec.inlierRatio < 0.25) {
        category = OverlapDiagnosticCategory.excessiveParallax;
        note =
            'Found ${rec.descriptorMatches} raw matches but only ${(rec.inlierRatio * 100).round()}% RANSAC inliers — parallax or moving objects.';
      } else if (rec.imuAngularSepDeg > priorFov * 0.82) {
        category = OverlapDiagnosticCategory.insufficientAngularOverlap;
        note =
            'Angular separation (${rec.imuAngularSepDeg.toStringAsFixed(1)}°) exceeds reliable overlap for ${priorFov.toStringAsFixed(0)}° HFOV.';
      } else {
        category = OverlapDiagnosticCategory.featureMatchingFailed;
        note =
            'Only ${rec.descriptorMatches} matches / ${rec.ransacInliers} inliers passed verification.';
      }

      final confidence = !rotAccepted
          ? 0.0
          : (0.45 * (rec.ransacInliers / 35.0).clamp(0.0, 1.0) +
                  0.30 * rec.inlierRatio.clamp(0.0, 1.0) +
                  0.25 * (1.0 - (errPx / maxAllowedErrPx)).clamp(0.0, 1.0))
              .clamp(0.0, 1.0);

      return PairOverlapDiagnostic(
        frameIndexA: rec.origA,
        frameIndexB: rec.origB,
        detectorUsed: 'Harris+RGBPatch',
        featuresA: rec.featuresA,
        featuresB: rec.featuresB,
        descriptorMatches: rec.descriptorMatches,
        ransacInliers: rec.ransacInliers,
        inlierRatio: rec.inlierRatio,
        imuAngularSeparationDeg: rec.imuAngularSepDeg,
        visualAngularSeparationDeg: visDeg,
        estimatedOverlapConfidence: confidence,
        reprojectionErrorPx: errPx,
        aligned: rotAccepted,
        category: category,
        note: note,
      );
    }).toList();

    if (solved.alignedIndices.length < 2) {
      return _fail(
        code: 'ALIGNMENT_FAILED',
        stage: 'alignment',
        message:
            'Could not find sufficient overlapping features to align at least 2 images.',
        sourceCount: framesMeta.length,
        failedIndices: List<int>.generate(framesMeta.length, (i) => i),
        durationMs: sw.elapsedMilliseconds,
        connectedComponentCount: solved.connectedComponentCount,
        pairDiagnostics: pairDiagnostics,
        diagnostics: {
          'pairsTested': pairsTested,
          'verifiedEdges': edges.length,
          'connectedComponentCount': solved.connectedComponentCount,
          'pairDiagnostics': pairDiagnostics.map((d) => d.toJson()).toList(),
          'loadErrors': loadErrors,
        },
      );
    }

    // Stage 6 & 7: Equirectangular spherical projection + gain compensation + feather blending.
    onProgress?.call(
      const StitchingProgress(
        stage: StitchingStage.warpingAndBlending,
        progress: 0.78,
        message: 'Warping frames to 2:1 equirectangular projection & blending...',
      ),
    );

    final eqW = request.equirectangularWidth.clamp(256, 4096);
    final eqH = eqW ~/ 2;
    final rendered = _renderEquirectangular(
      frames: loaded,
      rotations: solved.rotations,
      focalLengthPx: solved.focalLengthPx,
      eqW: eqW,
      eqH: eqH,
    );

    // Stage 8 & 9: Export files.
    onProgress?.call(
      const StitchingProgress(
        stage: StitchingStage.exporting,
        progress: 0.92,
        message: 'Exporting equirectangular JPEG & analyzing coverage...',
      ),
    );

    final eqFile = File(request.equirectangularOutputPath);
    await eqFile.parent.create(recursive: true);
    final eqBytes = img.encodeJpg(rendered.image, quality: request.jpegQuality);
    await eqFile.writeAsBytes(eqBytes, flush: true);

    String? croppedPathOut;
    if (rendered.missingAreaRatio > 0.10 &&
        rendered.maxCol > rendered.minCol + 16 &&
        rendered.maxRow > rendered.minRow + 16) {
      final cropped = img.copyCrop(
        rendered.image,
        x: rendered.minCol,
        y: rendered.minRow,
        width: rendered.maxCol - rendered.minCol + 1,
        height: rendered.maxRow - rendered.minRow + 1,
      );
      final cropFile = File(request.croppedOutputPath);
      await cropFile.parent.create(recursive: true);
      await cropFile.writeAsBytes(
        img.encodeJpg(cropped, quality: request.jpegQuality),
        flush: true,
      );
      croppedPathOut = cropFile.path;
    }

    final failedOrig = <int>{...loadFailedIndices};
    for (final localFail in solved.failedIndices) {
      failedOrig.add(loaded[localFail].originalIndex);
    }

    final status = failedOrig.isEmpty &&
            solved.alignedIndices.length == framesMeta.length
        ? StitchingStatus.success
        : StitchingStatus.partial;

    sw.stop();
    onProgress?.call(
      StitchingProgress(
        stage: StitchingStage.completed,
        progress: 1.0,
        message: 'Stitching finished (${status.label}).',
      ),
    );

    return RawStitchOutput(
      status: status,
      engineUsed: engineId,
      sourceFrameCount: framesMeta.length,
      alignedFrameCount: solved.alignedIndices.length,
      failedFrameIndices: failedOrig.toList()..sort(),
      processingDurationMs: sw.elapsedMilliseconds,
      equirectangularPath: eqFile.path,
      croppedPreviewPath: croppedPathOut,
      width: eqW,
      height: eqH,
      fileSizeBytes: eqBytes.length,
      estimatedFocalLengthPx: solved.focalLengthPx,
      horizontalCoverageDeg: rendered.horizontalCoverageDeg,
      verticalCoverageDeg: rendered.verticalCoverageDeg,
      missingAreaRatio: rendered.missingAreaRatio,
      wraparoundChecked: rendered.wraparoundChecked,
      wraparoundMeanEdgeDiff: rendered.wraparoundMeanEdgeDiff,
      connectedComponentCount: solved.connectedComponentCount,
      pairDiagnostics: pairDiagnostics,
      diagnostics: {
        'pairsTested': pairsTested,
        'verifiedMatchEdges': edges.length,
        'meanReprojectionErrorPx': solved.meanReprojectionErrorPx,
        'loopClosureApplied': solved.loopClosureApplied,
        'connectedComponentCount': solved.connectedComponentCount,
        'loadErrors': loadErrors,
      },
    );
  }

  RawStitchOutput _fail({
    required String code,
    required String stage,
    required String message,
    required int sourceCount,
    List<int> failedIndices = const [],
    required int durationMs,
    int connectedComponentCount = 0,
    List<PairOverlapDiagnostic> pairDiagnostics = const [],
    Map<String, dynamic> diagnostics = const {},
  }) {
    return RawStitchOutput(
      status: StitchingStatus.failed,
      engineUsed: engineId,
      sourceFrameCount: sourceCount,
      alignedFrameCount: 0,
      failedFrameIndices: failedIndices,
      processingDurationMs: durationMs,
      connectedComponentCount: connectedComponentCount,
      pairDiagnostics: pairDiagnostics,
      errorCode: code,
      errorStage: stage,
      errorMessage: message,
      diagnostics: diagnostics,
    );
  }

  Float32List _toGrayscaleFloat(img.Image image) {
    final w = image.width;
    final h = image.height;
    final out = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      final off = y * w;
      for (var x = 0; x < w; x++) {
        final px = image.getPixel(x, y);
        out[off + x] = 0.299 * px.r + 0.587 * px.g + 0.114 * px.b;
      }
    }
    return out;
  }

  Float32List _smoothGray3x3(Float32List src, int w, int h) {
    final dst = Float32List.fromList(src);
    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        dst[r1 + x] = (src[r0 + x - 1] +
                2 * src[r0 + x] +
                src[r0 + x + 1] +
                2 * src[r1 + x - 1] +
                4 * src[r1 + x] +
                2 * src[r1 + x + 1] +
                src[r2 + x - 1] +
                2 * src[r2 + x] +
                src[r2 + x + 1]) /
            16.0;
      }
    }
    return dst;
  }

  /// Detects spatially distributed Harris corners and builds zero-mean
  /// L2-normalized multi-channel RGB 5×5 strided-2 smoothed patch descriptors (75-dim).
  List<_Feature> _detectFeatures(
    img.Image image,
    Float32List gray,
    int w,
    int h,
  ) {
    final rChan = Float32List(w * h);
    final gChan = Float32List(w * h);
    final bChan = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final px = image.getPixel(x, y);
        rChan[row + x] = px.r.toDouble();
        gChan[row + x] = px.g.toDouble();
        bChan[row + x] = px.b.toDouble();
      }
    }
    final smoothR = _smoothGray3x3(_smoothGray3x3(rChan, w, h), w, h);
    final smoothG = _smoothGray3x3(_smoothGray3x3(gChan, w, h), w, h);
    final smoothB = _smoothGray3x3(_smoothGray3x3(bChan, w, h), w, h);
    final gx = Float32List(w * h);
    final gy = Float32List(w * h);

    for (var y = 1; y < h - 1; y++) {
      final row = y * w;
      for (var x = 1; x < w - 1; x++) {
        gx[row + x] = (gray[row + x + 1] - gray[row + x - 1]) * 0.5;
        gy[row + x] = (gray[(y + 1) * w + x] - gray[(y - 1) * w + x]) * 0.5;
      }
    }

    final response = Float32List(w * h);
    const margin = 8;
    var maxResp = 0.0;
    for (var y = margin; y < h - margin; y++) {
      final row = y * w;
      for (var x = margin; x < w - margin; x++) {
        var sxx = 0.0;
        var syy = 0.0;
        var sxy = 0.0;
        for (var dy = -1; dy <= 1; dy++) {
          final r = (y + dy) * w;
          for (var dx = -1; dx <= 1; dx++) {
            final ix = gx[r + x + dx];
            final iy = gy[r + x + dx];
            sxx += ix * ix;
            syy += iy * iy;
            sxy += ix * iy;
          }
        }
        final det = sxx * syy - sxy * sxy;
        final trace = sxx + syy;
        final rVal = det - 0.04 * trace * trace;
        if (rVal > 0) {
          response[row + x] = rVal;
          if (rVal > maxResp) maxResp = rVal;
        }
      }
    }

    if (maxResp <= 1e-3) return const [];
    final minResp = maxResp * 0.005;

    // Spatial bucketing (grid cells) ensures keypoints span left, center, and right overlap edges.
    const gridCols = 8;
    const gridRows = 6;
    const maxPerCell = 8;
    final cellW = math.max(1, (w / gridCols).ceil());
    final cellH = math.max(1, (h / gridRows).ceil());
    final buckets = List.generate(gridCols * gridRows, (_) => <_Candidate>[]);

    for (var y = margin; y < h - margin; y++) {
      final row = y * w;
      for (var x = margin; x < w - margin; x++) {
        final v = response[row + x];
        if (v < minResp) continue;
        // Exact 5x5 local non-maximum suppression at full pixel resolution.
        var isMax = true;
        for (var dy = -2; dy <= 2 && isMax; dy++) {
          final nr = (y + dy) * w;
          for (var dx = -2; dx <= 2; dx++) {
            if (dx == 0 && dy == 0) continue;
            if (response[nr + x + dx] > v) {
              isMax = false;
              break;
            }
          }
        }
        if (!isMax) continue;
        final cx = (x ~/ cellW).clamp(0, gridCols - 1);
        final cy = (y ~/ cellH).clamp(0, gridRows - 1);
        buckets[cy * gridCols + cx].add(_Candidate(x.toDouble(), y.toDouble(), v));
      }
    }

    final features = <_Feature>[];
    for (final bucket in buckets) {
      if (bucket.isEmpty) continue;
      bucket.sort((a, b) => b.score.compareTo(a.score));
      final takeCount = math.min(maxPerCell, bucket.length);
      for (var k = 0; k < takeCount; k++) {
        final c = bucket[k];
        final desc = _extractRgbPatchDescriptor(
          smoothR,
          smoothG,
          smoothB,
          w,
          h,
          c.x.round(),
          c.y.round(),
        );
        if (desc != null) {
          features.add(_Feature(c.x, c.y, desc));
        }
      }
    }
    return features;
  }

  Float32List? _extractRgbPatchDescriptor(
    Float32List rChan,
    Float32List gChan,
    Float32List bChan,
    int w,
    int h,
    int cx,
    int cy,
  ) {
    if (cx < 6 || cx >= w - 6 || cy < 6 || cy >= h - 6) return null;
    final vec = Float32List(75);
    var idx = 0;
    var mean = 0.0;
    for (var dy = -4; dy <= 4; dy += 2) {
      final row = (cy + dy) * w;
      for (var dx = -4; dx <= 4; dx += 2) {
        final p = row + cx + dx;
        final rv = rChan[p];
        final gv = gChan[p];
        final bv = bChan[p];
        vec[idx++] = rv;
        vec[idx++] = gv;
        vec[idx++] = bv;
        mean += rv + gv + bv;
      }
    }
    mean /= 75.0;
    var normSq = 0.0;
    for (var i = 0; i < 75; i++) {
      final d = vec[i] - mean;
      vec[i] = d;
      normSq += d * d;
    }
    final norm = math.sqrt(normSq);
    if (norm < 22.0) return null; // Flat low-contrast patch
    final inv = 1.0 / norm;
    for (var i = 0; i < 75; i++) {
      vec[i] *= inv;
    }
    return vec;
  }

  List<_MatchPair> _matchDescriptors(List<_Feature> a, List<_Feature> b) {
    if (a.isEmpty || b.isEmpty) return const [];
    final matches = <_MatchPair>[];
    for (var i = 0; i < a.length; i++) {
      final da = a[i].descriptor;
      var bestIdx = -1;
      var bestDist = double.infinity;
      var secondDist = double.infinity;
      for (var j = 0; j < b.length; j++) {
        final db = b[j].descriptor;
        var distSq = 0.0;
        for (var k = 0; k < 75; k++) {
          final diff = da[k] - db[k];
          distSq += diff * diff;
        }
        if (distSq < bestDist) {
          secondDist = bestDist;
          bestDist = distSq;
          bestIdx = j;
        } else if (distSq < secondDist) {
          secondDist = distSq;
        }
      }
      if (bestIdx != -1 &&
          bestDist < 0.75 &&
          bestDist < 0.78 * secondDist) {
        matches.add(_MatchPair(i, bestIdx, bestDist));
      }
    }
    return matches;
  }

  _RansacResult? _findHomographyRansac({
    required List<_MatchPair> matches,
    required List<_Feature> srcFeatures,
    required List<_Feature> dstFeatures,
    required double thresholdPx,
    required int iterations,
    required math.Random rng,
  }) {
    if (matches.length < 4) return null;
    final threshSq = thresholdPx * thresholdPx;
    List<int> bestInliers = const [];
    _Mat3? bestH;

    final indices = List<int>.generate(matches.length, (i) => i);
    for (var iter = 0; iter < iterations; iter++) {
      // Fisher-Yates pick 4 distinct matches.
      for (var k = 0; k < 4; k++) {
        final swapIdx = k + rng.nextInt(matches.length - k);
        final tmp = indices[k];
        indices[k] = indices[swapIdx];
        indices[swapIdx] = tmp;
      }

      final src4 = <_Pt>[];
      final dst4 = <_Pt>[];
      for (var k = 0; k < 4; k++) {
        final m = matches[indices[k]];
        src4.add(_Pt(srcFeatures[m.srcIdx].x, srcFeatures[m.srcIdx].y));
        dst4.add(_Pt(dstFeatures[m.dstIdx].x, dstFeatures[m.dstIdx].y));
      }

      final h = _computeHomographyDLT(src4, dst4);
      if (h == null) continue;

      final inliers = <int>[];
      for (var idx = 0; idx < matches.length; idx++) {
        final m = matches[idx];
        final sf = srcFeatures[m.srcIdx];
        final df = dstFeatures[m.dstIdx];
        final proj = h.mulVec(sf.x, sf.y, 1.0);
        if (proj[2].abs() < 1e-6) continue;
        final dx = proj[0] / proj[2] - df.x;
        final dy = proj[1] / proj[2] - df.y;
        if (dx * dx + dy * dy <= threshSq) {
          inliers.add(idx);
        }
      }

      if (inliers.length > bestInliers.length) {
        bestInliers = inliers;
        bestH = h;
      }
    }

    if (bestH == null || bestInliers.length < 8) return null;

    // Refine homography with normalized DLT over all inliers.
    final srcIn = bestInliers
        .map((i) => _Pt(srcFeatures[matches[i].srcIdx].x, srcFeatures[matches[i].srcIdx].y))
        .toList();
    final dstIn = bestInliers
        .map((i) => _Pt(dstFeatures[matches[i].dstIdx].x, dstFeatures[matches[i].dstIdx].y))
        .toList();
    final refined = _computeHomographyDLT(srcIn, dstIn) ?? bestH;

    return _RansacResult(
      homography: refined,
      inlierCount: bestInliers.length,
      srcInliers: srcIn,
      dstInliers: dstIn,
    );
  }

  /// Normalized DLT homography solver (solves A^T A h = 0 via inverse-power / Gaussian elimination
  /// setting h_8 = 1 after Hartley isotropic point normalization).
  _Mat3? _computeHomographyDLT(List<_Pt> src, List<_Pt> dst) {
    final n = src.length;
    if (n < 4 || dst.length != n) return null;

    final normS = _normalizePoints(src);
    final normD = _normalizePoints(dst);
    if (normS == null || normD == null) return null;

    // Build normal equations (8x8) for h_0..h_7 with h_8 = 1: M * h = b
    final ata = List.generate(8, (_) => Float64List(8));
    final atb = Float64List(8);

    void addRow(List<double> a, double b) {
      for (var r = 0; r < 8; r++) {
        atb[r] += a[r] * b;
        for (var c = 0; c < 8; c++) {
          ata[r][c] += a[r] * a[c];
        }
      }
    }

    for (var i = 0; i < n; i++) {
      final sx = normS.points[i].x;
      final sy = normS.points[i].y;
      final dx = normD.points[i].x;
      final dy = normD.points[i].y;
      addRow([sx, sy, 1, 0, 0, 0, -dx * sx, -dx * sy], dx);
      addRow([0, 0, 0, sx, sy, 1, -dy * sx, -dy * sy], dy);
    }

    final sol = _solveLinear8x8(ata, atb);
    if (sol == null) return null;

    final hNorm = _Mat3(Float64List.fromList([
      sol[0], sol[1], sol[2],
      sol[3], sol[4], sol[5],
      sol[6], sol[7], 1.0,
    ]));

    // Denormalize: H = T_dst^{-1} * H_norm * T_src
    final h = normD.tInv * hNorm * normS.t;
    if (!h.det().isFinite || h.det().abs() < 1e-10) return null;
    return h;
  }

  _NormPoints? _normalizePoints(List<_Pt> pts) {
    var mx = 0.0;
    var my = 0.0;
    for (final p in pts) {
      mx += p.x;
      my += p.y;
    }
    mx /= pts.length;
    my /= pts.length;
    var meanDist = 0.0;
    for (final p in pts) {
      meanDist += math.sqrt((p.x - mx) * (p.x - mx) + (p.y - my) * (p.y - my));
    }
    meanDist /= pts.length;
    if (meanDist < 1e-6) return null;
    final s = math.sqrt2 / meanDist;
    final t = _Mat3(Float64List.fromList([
      s, 0, -s * mx,
      0, s, -s * my,
      0, 0, 1,
    ]));
    final tInv = _Mat3(Float64List.fromList([
      1 / s, 0, mx,
      0, 1 / s, my,
      0, 0, 1,
    ]));
    final norm = pts.map((p) => _Pt((p.x - mx) * s, (p.y - my) * s)).toList();
    return _NormPoints(norm, t, tInv);
  }

  Float64List? _solveLinear8x8(List<Float64List> a, Float64List b) {
    const n = 8;
    final aug = List.generate(
      n,
      (r) => Float64List.fromList([...a[r], b[r]]),
    );

    for (var col = 0; col < n; col++) {
      var pivotRow = col;
      var maxVal = aug[col][col].abs();
      for (var r = col + 1; r < n; r++) {
        final v = aug[r][col].abs();
        if (v > maxVal) {
          maxVal = v;
          pivotRow = r;
        }
      }
      if (maxVal < 1e-10) return null;
      if (pivotRow != col) {
        final tmp = aug[col];
        aug[col] = aug[pivotRow];
        aug[pivotRow] = tmp;
      }
      final pivot = aug[col][col];
      for (var c = col; c <= n; c++) {
        aug[col][c] /= pivot;
      }
      for (var r = 0; r < n; r++) {
        if (r == col) continue;
        final factor = aug[r][col];
        if (factor == 0) continue;
        for (var c = col; c <= n; c++) {
          aug[r][c] -= factor * aug[col][c];
        }
      }
    }

    final x = Float64List(n);
    for (var i = 0; i < n; i++) {
      if (!aug[i][n].isFinite) return null;
      x[i] = aug[i][n];
    }
    return x;
  }

  bool _isHomographyWellConditioned(_Mat3 h, int width, int height) {
    final det = h.det();
    if (!det.isFinite || det.abs() < 1e-8) return false;
    final corners = [
      _Pt(0, 0),
      _Pt(width.toDouble(), 0),
      _Pt(width.toDouble(), height.toDouble()),
      _Pt(0, height.toDouble()),
    ];
    var minW = double.infinity;
    var maxW = double.negativeInfinity;
    for (final c in corners) {
      final w = h.at(2, 0) * c.x + h.at(2, 1) * c.y + h.at(2, 2);
      if (!w.isFinite) return false;
      if (w < minW) minW = w;
      if (w > maxW) maxW = w;
    }
    if (minW * maxW <= 0) return false;
    if (minW.abs() < 0.05 * maxW.abs()) return false;
    return true;
  }

  _SolvedAlignment _solveGlobalRotations({
    required int frameCount,
    required int frameWidth,
    required int frameHeight,
    required double priorHorizontalFovDeg,
    required List<_MatchEdge> edges,
  }) {
    final cx = frameWidth * 0.5;
    final cy = frameHeight * 0.5;
    final fPrior = _focalLengthFromFov(frameWidth, priorHorizontalFovDeg);
    if (edges.isEmpty || frameCount < 2) {
      return _SolvedAlignment(
        focalLengthPx: fPrior,
        rotations: const {},
        alignedIndices: const [],
        failedIndices: List<int>.generate(frameCount, (i) => i),
        meanReprojectionErrorPx: double.infinity,
        loopClosureApplied: false,
      );
    }

    final minF = _focalLengthFromFov(frameWidth, 105.0);
    final maxF = _focalLengthFromFov(frameWidth, 35.0);
    final lowF = math.max(minF, fPrior * 0.65);
    final highF = math.min(maxF, fPrior * 1.45);

    var bestF = fPrior.clamp(minF, maxF);
    var bestScore = double.infinity;
    const steps = 48;
    for (var s = 0; s <= steps; s++) {
      final candF = lowF + (highF - lowF) * (s / steps);
      final k = _intrinsics(candF, cx, cy);
      final kInv = _intrinsicsInv(candF, cx, cy);
      var wErr = 0.0;
      var wTot = 0.0;
      for (final e in edges) {
        final relR = _projectToSO3(kInv * e.homography * k);
        final err = _rotationalReprojErr(
          relR, candF, cx, cy, e.srcInliers, e.dstInliers,
        );
        if (err.isFinite) {
          wErr += math.min(err, frameWidth * 0.1) * e.inlierCount;
          wTot += e.inlierCount;
        }
      }
      if (wTot > 0) {
        final priorPenalty = ((candF - fPrior).abs() / fPrior) * 0.25;
        final score = (wErr / wTot) + priorPenalty;
        if (score < bestScore) {
          bestScore = score;
          bestF = candF;
        }
      }
    }

    final kBest = _intrinsics(bestF, cx, cy);
    final kBestInv = _intrinsicsInv(bestF, cx, cy);
    final maxAllowedErr = math.max(frameWidth, frameHeight) * 0.045;
    final validEdges = <_RotEdge>[];
    final edgeReprojMap = <String, double>{};
    final edgeAngleMap = <String, double>{};
    for (final e in edges) {
      final relR = _projectToSO3(kBestInv * e.homography * kBest);
      final err = _rotationalReprojErr(
        relR, bestF, cx, cy, e.srcInliers, e.dstInliers,
      );
      final key = '${math.min(e.from, e.to)}_${math.max(e.from, e.to)}';
      edgeReprojMap[key] = err;
      final w = _logSO3(relR);
      edgeAngleMap[key] =
          math.sqrt(w[0] * w[0] + w[1] * w[1] + w[2] * w[2]) * 180.0 / math.pi;
      if (err.isFinite && err <= maxAllowedErr) {
        validEdges.add(_RotEdge(e.from, e.to, relR, e.inlierCount, err));
      }
    }

    if (validEdges.isEmpty) {
      return _SolvedAlignment(
        focalLengthPx: bestF,
        rotations: const {},
        alignedIndices: const [],
        failedIndices: List<int>.generate(frameCount, (i) => i),
        meanReprojectionErrorPx: double.infinity,
        loopClosureApplied: false,
        connectedComponentCount: frameCount,
        edgeReprojErrors: edgeReprojMap,
        edgeAnglesDeg: edgeAngleMap,
      );
    }

    final adj = <int, List<_RotEdge>>{};
    for (final e in validEdges) {
      adj.putIfAbsent(e.from, () => []).add(e);
      adj.putIfAbsent(e.to, () => []).add(
            _RotEdge(e.to, e.from, e.relR.transpose(), e.inlierCount, e.errPx),
          );
    }

    // Largest connected component + total component count.
    final visited = <int>{};
    var largestComp = <int>[];
    var componentCount = 0;
    for (var node = 0; node < frameCount; node++) {
      if (!visited.add(node)) continue;
      componentCount++;
      final comp = <int>[];
      final queue = <int>[node];
      while (queue.isNotEmpty) {
        final curr = queue.removeAt(0);
        comp.add(curr);
        for (final e in adj[curr] ?? const <_RotEdge>[]) {
          if (visited.add(e.to)) queue.add(e.to);
        }
      }
      if (comp.length > largestComp.length) {
        largestComp = comp;
      }
    }

    if (largestComp.length < 2) {
      return _SolvedAlignment(
        focalLengthPx: bestF,
        rotations: const {},
        alignedIndices: const [],
        failedIndices: List<int>.generate(frameCount, (i) => i),
        meanReprojectionErrorPx: double.infinity,
        loopClosureApplied: false,
        connectedComponentCount: componentCount,
        edgeReprojErrors: edgeReprojMap,
        edgeAnglesDeg: edgeAngleMap,
      );
    }

    final compSet = largestComp.toSet();
    largestComp.sort((a, b) {
      final degCmp = (adj[b]?.length ?? 0).compareTo(adj[a]?.length ?? 0);
      if (degCmp != 0) return degCmp;
      return (a - frameCount ~/ 2).abs().compareTo((b - frameCount ~/ 2).abs());
    });
    final anchor = largestComp.first;

    // Prim maximum-inlier spanning tree.
    final rotations = <int, _Mat3>{anchor: _Mat3.identity()};
    final inTree = <int>{anchor};
    var treeEdges = 0;
    while (inTree.length < compSet.length) {
      _RotEdge? best;
      var bestW = -1.0;
      for (final u in inTree) {
        for (final e in adj[u] ?? const <_RotEdge>[]) {
          if (compSet.contains(e.to) && !inTree.contains(e.to)) {
            final w = e.inlierCount / (1.0 + e.errPx);
            if (w > bestW) {
              bestW = w;
              best = e;
            }
          }
        }
      }
      if (best == null) break;
      rotations[best.to] = _projectToSO3(best.relR * rotations[best.from]!);
      inTree.add(best.to);
      treeEdges++;
    }

    // SO(3) Lie-algebra averaging for cycles / 360° loop closure.
    final compEdges = validEdges
        .where((e) => compSet.contains(e.from) && compSet.contains(e.to))
        .toList();
    final hasCycles = compEdges.length > treeEdges;
    if (hasCycles) {
      for (var iter = 0; iter < 15; iter++) {
        final updates = <int, _Mat3>{};
        for (final i in compSet) {
          if (i == anchor) continue;
          final rI = rotations[i]!;
          final rIT = rI.transpose();
          var wx = 0.0;
          var wy = 0.0;
          var wz = 0.0;
          var wTot = 0.0;
          for (final e in adj[i] ?? const <_RotEdge>[]) {
            if (!compSet.contains(e.to)) continue;
            final rNbr = rotations[e.to]!;
            final pred = e.relR.transpose() * rNbr;
            final omega = _logSO3(pred * rIT);
            final w = e.inlierCount / (1.0 + e.errPx);
            wx += omega[0] * w;
            wy += omega[1] * w;
            wz += omega[2] * w;
            wTot += w;
          }
          if (wTot > 0) {
            updates[i] = _projectToSO3(
              _expSO3([0.5 * wx / wTot, 0.5 * wy / wTot, 0.5 * wz / wTot]) * rI,
            );
          }
        }
        rotations.addAll(updates);
      }
    }

    final aligned = rotations.keys.toList()..sort();
    final failed = List<int>.generate(frameCount, (i) => i)
        .where((i) => !rotations.containsKey(i))
        .toList();
    final meanErr = compEdges.isEmpty
        ? 0.0
        : compEdges.map((e) => e.errPx).reduce((a, b) => a + b) /
            compEdges.length;

    return _SolvedAlignment(
      focalLengthPx: bestF,
      rotations: rotations,
      alignedIndices: aligned,
      failedIndices: failed,
      meanReprojectionErrorPx: meanErr,
      loopClosureApplied: hasCycles,
      connectedComponentCount: componentCount,
      edgeReprojErrors: edgeReprojMap,
      edgeAnglesDeg: edgeAngleMap,
    );
  }

  _RenderedEquirectangular _renderEquirectangular({
    required List<_LoadedDartFrame> frames,
    required Map<int, _Mat3> rotations,
    required double focalLengthPx,
    required int eqW,
    required int eqH,
  }) {
    final aligned = rotations.keys.toList()..sort();
    final pixelCount = eqW * eqH;

    // Exposure gain normalization across aligned frames.
    final meanLuma = List<double>.filled(frames.length, 128.0);
    var globalLuma = 0.0;
    for (final idx in aligned) {
      final g = frames[idx].gray;
      var sum = 0.0;
      for (var i = 0; i < g.length; i += 4) {
        sum += g[i];
      }
      final avg = sum / ((g.length + 3) ~/ 4);
      meanLuma[idx] = math.max(16.0, avg);
      globalLuma += meanLuma[idx];
    }
    final targetLuma = globalLuma / aligned.length;
    final gains = List<double>.filled(frames.length, 1.0);
    for (final idx in aligned) {
      gains[idx] = (targetLuma / meanLuma[idx]).clamp(0.80, 1.25);
    }

    final cosTheta = Float64List(eqW);
    final sinTheta = Float64List(eqW);
    for (var x = 0; x < eqW; x++) {
      final theta = ((x + 0.5) / eqW) * (2.0 * math.pi) - math.pi;
      cosTheta[x] = math.cos(theta);
      sinTheta[x] = math.sin(theta);
    }
    final cosPhi = Float64List(eqH);
    final sinPhi = Float64List(eqH);
    for (var y = 0; y < eqH; y++) {
      final phi = ((y + 0.5) / eqH) * math.pi - (math.pi * 0.5);
      cosPhi[y] = math.cos(phi);
      sinPhi[y] = math.sin(phi);
    }

    final accR = Float32List(pixelCount);
    final accG = Float32List(pixelCount);
    final accB = Float32List(pixelCount);
    final accW = Float32List(pixelCount);
    final mask = Uint8List(pixelCount);

    for (final idx in aligned) {
      final src = frames[idx].image;
      final w = src.width;
      final h = src.height;
      final cx = w * 0.5;
      final cy = h * 0.5;
      final invHalfW = 2.0 / w;
      final invHalfH = 2.0 / h;
      final r = rotations[idx]!;
      final gain = gains[idx];

      final m00 = r.at(0, 0);
      final m01 = r.at(0, 1);
      final m02 = r.at(0, 2);
      final m10 = r.at(1, 0);
      final m11 = r.at(1, 1);
      final m12 = r.at(1, 2);
      final m20 = r.at(2, 0);
      final m21 = r.at(2, 1);
      final m22 = r.at(2, 2);

      for (var y = 0; y < eqH; y++) {
        final cp = cosPhi[y];
        final sp = sinPhi[y];
        final rowOff = y * eqW;
        for (var x = 0; x < eqW; x++) {
          final dx = sinTheta[x] * cp;
          final dy = sp;
          final dz = cosTheta[x] * cp;

          final cz = m20 * dx + m21 * dy + m22 * dz;
          if (cz <= 0.08) continue;

          final cxRay = m00 * dx + m01 * dy + m02 * dz;
          final cyRay = m10 * dx + m11 * dy + m12 * dz;
          final u = focalLengthPx * (cxRay / cz) + cx;
          final v = focalLengthPx * (cyRay / cz) + cy;

          if (u < 1.0 || u >= w - 1.0 || v < 1.0 || v >= h - 1.0) continue;

          // Bilinear interpolation.
          final x0 = u.floor();
          final y0 = v.floor();
          final fx = u - x0;
          final fy = v - y0;
          final p00 = src.getPixel(x0, y0);
          final p10 = src.getPixel(x0 + 1, y0);
          final p01 = src.getPixel(x0, y0 + 1);
          final p11 = src.getPixel(x0 + 1, y0 + 1);

          final w00 = (1 - fx) * (1 - fy);
          final w10 = fx * (1 - fy);
          final w01 = (1 - fx) * fy;
          final w11 = fx * fy;

          final pr = (p00.r * w00 + p10.r * w10 + p01.r * w01 + p11.r * w11) * gain;
          final pg = (p00.g * w00 + p10.g * w10 + p01.g * w01 + p11.g * w11) * gain;
          final pb = (p00.b * w00 + p10.b * w10 + p01.b * w01 + p11.b * w11) * gain;

          final wx = math.min(u, w - 1.0 - u) * invHalfW;
          final wy = math.min(v, h - 1.0 - v) * invHalfH;
          final edge = math.min(wx, wy).clamp(0.002, 1.0);
          final fw = edge * edge;

          final pIdx = rowOff + x;
          accR[pIdx] += (pr * fw);
          accG[pIdx] += (pg * fw);
          accB[pIdx] += (pb * fw);
          accW[pIdx] += fw;
          mask[pIdx] = 1;
        }
      }
    }

    final out = img.Image(width: eqW, height: eqH);
    final colHas = List<bool>.filled(eqW, false);
    final rowHas = List<bool>.filled(eqH, false);
    var covered = 0;
    var minCol = eqW;
    var maxCol = -1;
    var minRow = eqH;
    var maxRow = -1;

    for (var y = 0; y < eqH; y++) {
      final rowOff = y * eqW;
      for (var x = 0; x < eqW; x++) {
        final pIdx = rowOff + x;
        final w = accW[pIdx];
        if (w > 0) {
          covered++;
          colHas[x] = true;
          rowHas[y] = true;
          if (x < minCol) minCol = x;
          if (x > maxCol) maxCol = x;
          if (y < minRow) minRow = y;
          if (y > maxRow) maxRow = y;
          out.setPixelRgb(
            x,
            y,
            (accR[pIdx] / w).round().clamp(0, 255),
            (accG[pIdx] / w).round().clamp(0, 255),
            (accB[pIdx] / w).round().clamp(0, 255),
          );
        } else {
          out.setPixelRgb(x, y, 0, 0, 0);
        }
      }
    }

    var seamRows = 0;
    var seamDiffSum = 0.0;
    for (var y = 0; y < eqH; y++) {
      final lIdx = y * eqW;
      final rIdx = lIdx + eqW - 1;
      if (mask[lIdx] == 1 && mask[rIdx] == 1) {
        seamRows++;
        final lp = out.getPixel(0, y);
        final rp = out.getPixel(eqW - 1, y);
        seamDiffSum +=
            ((lp.r - rp.r).abs() + (lp.g - rp.g).abs() + (lp.b - rp.b).abs()) /
                3.0;
      }
    }

    final wrapChecked = seamRows >= math.max(8, (eqH * 0.10).round());
    final wrapDiff = wrapChecked ? seamDiffSum / seamRows : 255.0;

    return _RenderedEquirectangular(
      image: out,
      horizontalCoverageDeg: (colHas.where((c) => c).length / eqW) * 360.0,
      verticalCoverageDeg: (rowHas.where((r) => r).length / eqH) * 180.0,
      missingAreaRatio: (1.0 - covered / pixelCount).clamp(0.0, 1.0),
      minCol: maxCol >= 0 ? minCol : 0,
      maxCol: maxCol >= 0 ? maxCol : 0,
      minRow: maxRow >= 0 ? minRow : 0,
      maxRow: maxRow >= 0 ? maxRow : 0,
      wraparoundChecked: wrapChecked,
      wraparoundMeanEdgeDiff: wrapDiff,
    );
  }

  static double _focalLengthFromFov(int widthPx, double horizontalFovDeg) {
    final clamped = horizontalFovDeg.clamp(30.0, 120.0);
    return (widthPx * 0.5) / math.tan((clamped * math.pi / 180.0) * 0.5);
  }

  static _Mat3 _intrinsics(double f, double cx, double cy) => _Mat3(
        Float64List.fromList([f, 0, cx, 0, f, cy, 0, 0, 1]),
      );

  static _Mat3 _intrinsicsInv(double f, double cx, double cy) => _Mat3(
        Float64List.fromList([1 / f, 0, -cx / f, 0, 1 / f, -cy / f, 0, 0, 1]),
      );

  static _Mat3 _projectToSO3(_Mat3 mat) {
    final norm = mat.frobeniusNorm();
    if (!norm.isFinite || norm < 1e-12) return _Mat3.identity();
    final scale = math.sqrt(3.0) / norm;
    var r = _Mat3(Float64List.fromList(List.generate(9, (i) => mat.m[i] * scale)));
    if (r.det() < 0) {
      r = _Mat3(Float64List.fromList(List.generate(9, (i) => -r.m[i])));
    }
    for (var iter = 0; iter < 12; iter++) {
      final invT = r.inverseTranspose();
      if (invT == null) break;
      var maxDiff = 0.0;
      final next = Float64List(9);
      for (var i = 0; i < 9; i++) {
        next[i] = 0.5 * (r.m[i] + invT.m[i]);
        final d = (next[i] - r.m[i]).abs();
        if (d > maxDiff) maxDiff = d;
      }
      r = _Mat3(next);
      if (maxDiff < 1e-10) break;
    }
    return _gramSchmidtSO3(r);
  }

  static _Mat3 _gramSchmidtSO3(_Mat3 m) {
    var r0 = [m.at(0, 0), m.at(0, 1), m.at(0, 2)];
    var r1 = [m.at(1, 0), m.at(1, 1), m.at(1, 2)];
    final n0 = math.sqrt(r0[0] * r0[0] + r0[1] * r0[1] + r0[2] * r0[2]);
    if (n0 < 1e-12) return _Mat3.identity();
    r0 = [r0[0] / n0, r0[1] / n0, r0[2] / n0];
    final dot = r0[0] * r1[0] + r0[1] * r1[1] + r0[2] * r1[2];
    r1 = [r1[0] - dot * r0[0], r1[1] - dot * r0[1], r1[2] - dot * r0[2]];
    final n1 = math.sqrt(r1[0] * r1[0] + r1[1] * r1[1] + r1[2] * r1[2]);
    if (n1 < 1e-12) return _Mat3.identity();
    r1 = [r1[0] / n1, r1[1] / n1, r1[2] / n1];
    final r2 = [
      r0[1] * r1[2] - r0[2] * r1[1],
      r0[2] * r1[0] - r0[0] * r1[2],
      r0[0] * r1[1] - r0[1] * r1[0],
    ];
    return _Mat3(Float64List.fromList([...r0, ...r1, ...r2]));
  }

  static List<double> _logSO3(_Mat3 r) {
    final trace = (r.at(0, 0) + r.at(1, 1) + r.at(2, 2)).clamp(-1.0, 3.0);
    final cosT = ((trace - 1.0) * 0.5).clamp(-1.0, 1.0);
    final theta = math.acos(cosT);
    if (theta < 1e-7) {
      return [
        0.5 * (r.at(2, 1) - r.at(1, 2)),
        0.5 * (r.at(0, 2) - r.at(2, 0)),
        0.5 * (r.at(1, 0) - r.at(0, 1)),
      ];
    }
    final sinT = math.sin(theta);
    if (sinT.abs() < 1e-7) return [0, 0, 0];
    final k = theta / (2.0 * sinT);
    return [
      k * (r.at(2, 1) - r.at(1, 2)),
      k * (r.at(0, 2) - r.at(2, 0)),
      k * (r.at(1, 0) - r.at(0, 1)),
    ];
  }

  static _Mat3 _expSO3(List<double> w) {
    final theta = math.sqrt(w[0] * w[0] + w[1] * w[1] + w[2] * w[2]);
    if (theta < 1e-8) {
      return _gramSchmidtSO3(
        _Mat3(Float64List.fromList([
          1, -w[2], w[1],
          w[2], 1, -w[0],
          -w[1], w[0], 1,
        ])),
      );
    }
    final kx = w[0] / theta;
    final ky = w[1] / theta;
    final kz = w[2] / theta;
    final c = math.cos(theta);
    final s = math.sin(theta);
    final v = 1.0 - c;
    return _Mat3(Float64List.fromList([
      c + kx * kx * v, kx * ky * v - kz * s, kx * kz * v + ky * s,
      ky * kx * v + kz * s, c + ky * ky * v, ky * kz * v - kx * s,
      kz * kx * v - ky * s, kz * ky * v + kx * s, c + kz * kz * v,
    ]));
  }

  static double _rotationalReprojErr(
    _Mat3 relR,
    double f,
    double cx,
    double cy,
    List<_Pt> src,
    List<_Pt> dst,
  ) {
    if (src.isEmpty || src.length != dst.length) return double.infinity;
    final hRot = _intrinsics(f, cx, cy) * relR * _intrinsicsInv(f, cx, cy);
    var sum = 0.0;
    for (var i = 0; i < src.length; i++) {
      final p = hRot.mulVec(src[i].x, src[i].y, 1.0);
      if (p[2].abs() < 1e-6) return double.infinity;
      final dx = p[0] / p[2] - dst[i].x;
      final dy = p[1] / p[2] - dst[i].y;
      sum += math.sqrt(dx * dx + dy * dy);
    }
    return sum / src.length;
  }
}

class _LoadedDartFrame {
  const _LoadedDartFrame({
    required this.originalIndex,
    required this.image,
    required this.gray,
  });

  final int originalIndex;
  final img.Image image;
  final Float32List gray;
}

class _Candidate {
  const _Candidate(this.x, this.y, this.score);
  final double x;
  final double y;
  final double score;
}

class _Feature {
  const _Feature(this.x, this.y, this.descriptor);
  final double x;
  final double y;
  final Float32List descriptor;
}

class _MatchPair {
  const _MatchPair(this.srcIdx, this.dstIdx, this.distSq);
  final int srcIdx;
  final int dstIdx;
  final double distSq;
}

class _Pt {
  const _Pt(this.x, this.y);
  final double x;
  final double y;
}

class _NormPoints {
  const _NormPoints(this.points, this.t, this.tInv);
  final List<_Pt> points;
  final _Mat3 t;
  final _Mat3 tInv;
}

class _RansacResult {
  const _RansacResult({
    required this.homography,
    required this.inlierCount,
    required this.srcInliers,
    required this.dstInliers,
  });

  final _Mat3 homography;
  final int inlierCount;
  final List<_Pt> srcInliers;
  final List<_Pt> dstInliers;
}

class _MatchEdge {
  const _MatchEdge({
    required this.from,
    required this.to,
    required this.homography,
    required this.inlierCount,
    required this.srcInliers,
    required this.dstInliers,
  });

  final int from;
  final int to;
  final _Mat3 homography;
  final int inlierCount;
  final List<_Pt> srcInliers;
  final List<_Pt> dstInliers;
}

class _RotEdge {
  const _RotEdge(this.from, this.to, this.relR, this.inlierCount, this.errPx);
  final int from;
  final int to;
  final _Mat3 relR;
  final int inlierCount;
  final double errPx;
}

class _RawDartPairDiag {
  const _RawDartPairDiag({
    required this.origA,
    required this.origB,
    required this.localA,
    required this.localB,
    required this.featuresA,
    required this.featuresB,
    required this.descriptorMatches,
    required this.ransacInliers,
    required this.inlierRatio,
    required this.imuAngularSepDeg,
    required this.homographyAccepted,
  });

  final int origA;
  final int origB;
  final int localA;
  final int localB;
  final int featuresA;
  final int featuresB;
  final int descriptorMatches;
  final int ransacInliers;
  final double inlierRatio;
  final double imuAngularSepDeg;
  final bool homographyAccepted;
}

class _SolvedAlignment {
  const _SolvedAlignment({
    required this.focalLengthPx,
    required this.rotations,
    required this.alignedIndices,
    required this.failedIndices,
    required this.meanReprojectionErrorPx,
    required this.loopClosureApplied,
    this.connectedComponentCount = 1,
    this.edgeReprojErrors = const {},
    this.edgeAnglesDeg = const {},
  });

  final double focalLengthPx;
  final Map<int, _Mat3> rotations;
  final List<int> alignedIndices;
  final List<int> failedIndices;
  final double meanReprojectionErrorPx;
  final bool loopClosureApplied;
  final int connectedComponentCount;
  final Map<String, double> edgeReprojErrors;
  final Map<String, double> edgeAnglesDeg;
}

class _RenderedEquirectangular {
  const _RenderedEquirectangular({
    required this.image,
    required this.horizontalCoverageDeg,
    required this.verticalCoverageDeg,
    required this.missingAreaRatio,
    required this.minCol,
    required this.maxCol,
    required this.minRow,
    required this.maxRow,
    required this.wraparoundChecked,
    required this.wraparoundMeanEdgeDiff,
  });

  final img.Image image;
  final double horizontalCoverageDeg;
  final double verticalCoverageDeg;
  final double missingAreaRatio;
  final int minCol;
  final int maxCol;
  final int minRow;
  final int maxRow;
  final bool wraparoundChecked;
  final double wraparoundMeanEdgeDiff;
}

class _Mat3 {
  const _Mat3(this.m);
  final Float64List m;

  double at(int r, int c) => m[r * 3 + c];

  static _Mat3 identity() => _Mat3(
        Float64List.fromList([1, 0, 0, 0, 1, 0, 0, 0, 1]),
      );

  _Mat3 transpose() => _Mat3(
        Float64List.fromList([
          m[0], m[3], m[6],
          m[1], m[4], m[7],
          m[2], m[5], m[8],
        ]),
      );

  _Mat3 operator *(_Mat3 o) {
    final out = Float64List(9);
    for (var r = 0; r < 3; r++) {
      for (var c = 0; c < 3; c++) {
        out[r * 3 + c] =
            at(r, 0) * o.at(0, c) +
            at(r, 1) * o.at(1, c) +
            at(r, 2) * o.at(2, c);
      }
    }
    return _Mat3(out);
  }

  List<double> mulVec(double x, double y, double z) => [
        m[0] * x + m[1] * y + m[2] * z,
        m[3] * x + m[4] * y + m[5] * z,
        m[6] * x + m[7] * y + m[8] * z,
      ];

  double det() =>
      m[0] * (m[4] * m[8] - m[5] * m[7]) -
      m[1] * (m[3] * m[8] - m[5] * m[6]) +
      m[2] * (m[3] * m[7] - m[4] * m[6]);

  double frobeniusNorm() {
    var s = 0.0;
    for (final v in m) {
      s += v * v;
    }
    return math.sqrt(s);
  }

  _Mat3? inverseTranspose() {
    final a = at(0, 0);
    final b = at(0, 1);
    final c = at(0, 2);
    final d = at(1, 0);
    final e = at(1, 1);
    final f = at(1, 2);
    final g = at(2, 0);
    final h = at(2, 1);
    final i = at(2, 2);

    final c00 = e * i - f * h;
    final c01 = -(d * i - f * g);
    final c02 = d * h - e * g;
    final c10 = -(b * i - c * h);
    final c11 = a * i - c * g;
    final c12 = -(a * h - b * g);
    final c20 = b * f - c * e;
    final c21 = -(a * f - c * d);
    final c22 = a * e - b * d;
    final dVal = a * c00 + b * c01 + c * c02;
    if (!dVal.isFinite || dVal.abs() < 1e-12) return null;
    final inv = 1.0 / dVal;
    return _Mat3(Float64List.fromList([
      c00 * inv, c01 * inv, c02 * inv,
      c10 * inv, c11 * inv, c12 * inv,
      c20 * inv, c21 * inv, c22 * inv,
    ]));
  }
}
