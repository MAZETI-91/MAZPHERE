import 'dart:io';
import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../../../core/constants/app_constants.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/models/panorama_models.dart';

/// Validates exported equirectangular panorama images for:
/// - File existence, integrity, and decodability
/// - Strict 2:1 aspect ratio
/// - Honest angular coverage & missing/blank region documentation
/// - Horizontal wraparound seam continuity (x = 0 vs x = width - 1)
/// - Honest complete-sphere vs partial classification
class EquirectangularValidator {
  const EquirectangularValidator();

  Future<EquirectangularValidation> validate({
    required String imagePath,
    required CaptureMode captureMode,
    double? reportedHorizontalCoverageDeg,
    double? reportedVerticalCoverageDeg,
    double? reportedMissingAreaRatio,
    bool? reportedWraparoundChecked,
    double? reportedWraparoundMeanEdgeDiff,
  }) async {
    final notes = <String>[];
    final file = File(imagePath);

    if (!await file.exists()) {
      return const EquirectangularValidation(
        isValidImage: false,
        width: 0,
        height: 0,
        aspectRatio: 0,
        matchesTwoToOneRatio: false,
        horizontalCoverageDeg: 0,
        verticalCoverageDeg: 0,
        missingAreaRatio: 1.0,
        wraparoundChecked: false,
        wraparoundContinuityPassed: false,
        wraparoundMeanEdgeDiff: 255.0,
        isCompleteSphere: false,
        coverageClassification: CoverageClassification.invalid,
        notes: ['Output image file does not exist on disk.'],
      );
    }

    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      return const EquirectangularValidation(
        isValidImage: false,
        width: 0,
        height: 0,
        aspectRatio: 0,
        matchesTwoToOneRatio: false,
        horizontalCoverageDeg: 0,
        verticalCoverageDeg: 0,
        missingAreaRatio: 1.0,
        wraparoundChecked: false,
        wraparoundContinuityPassed: false,
        wraparoundMeanEdgeDiff: 255.0,
        isCompleteSphere: false,
        coverageClassification: CoverageClassification.invalid,
        notes: ['Output image file is empty (0 bytes).'],
      );
    }

    final decoded = img.decodeImage(bytes);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return const EquirectangularValidation(
        isValidImage: false,
        width: 0,
        height: 0,
        aspectRatio: 0,
        matchesTwoToOneRatio: false,
        horizontalCoverageDeg: 0,
        verticalCoverageDeg: 0,
        missingAreaRatio: 1.0,
        wraparoundChecked: false,
        wraparoundContinuityPassed: false,
        wraparoundMeanEdgeDiff: 255.0,
        isCompleteSphere: false,
        coverageClassification: CoverageClassification.invalid,
        notes: ['Failed to decode output image pixels.'],
      );
    }

    final w = decoded.width;
    final h = decoded.height;
    final aspect = w / h;
    final matchesTwoToOne =
        (aspect - AppConstants.targetEquirectangularAspect).abs() <=
            AppConstants.aspectRatioTolerance;

    if (!matchesTwoToOne) {
      notes.add(
        'Aspect ratio is ${aspect.toStringAsFixed(3)}:1 (expected 2.000:1 for equirectangular projection).',
      );
    }

    // Measure pixel coverage & seam continuity directly from decoded image
    // when engine mask telemetry is not supplied (and cross-verify wraparound).
    final pixelScan = _inspectDecodedImage(decoded);

    final horizDeg =
        (reportedHorizontalCoverageDeg ?? pixelScan.horizontalCoverageDeg)
            .clamp(0.0, 360.0);
    final vertDeg =
        (reportedVerticalCoverageDeg ?? pixelScan.verticalCoverageDeg)
            .clamp(0.0, 180.0);
    final missingRatio =
        (reportedMissingAreaRatio ?? pixelScan.missingAreaRatio)
            .clamp(0.0, 1.0);

    final wrapChecked =
        reportedWraparoundChecked ?? pixelScan.wraparoundChecked;
    final wrapDiff = reportedWraparoundChecked != null &&
            reportedWraparoundMeanEdgeDiff != null
        ? reportedWraparoundMeanEdgeDiff
        : pixelScan.wraparoundMeanEdgeDiff;

    final wrapPassed =
        wrapChecked && wrapDiff <= AppConstants.maxWraparoundMeanEdgeDiff;

    if (!captureMode.supportsFullSphereCoverage) {
      notes.add(
        'Capture mode "${captureMode.label}" does not capture upper/lower spherical caps; full 360°×180° sphere cannot be claimed.',
      );
    }

    if (missingRatio > AppConstants.fullSphereMaxMissingAreaRatio) {
      final blankPct = (missingRatio * 100).toStringAsFixed(1);
      notes.add(
        'Uncovered / blank spherical area accounts for $blankPct% of the 2:1 equirectangular canvas (zenith, nadir, or missing yaw sector).',
      );
    }

    if (horizDeg < AppConstants.horizontal360MinHorizontalDeg) {
      notes.add(
        'Horizontal angular span is ${horizDeg.toStringAsFixed(1)}° (< 345°); full horizontal 360° wraparound is incomplete.',
      );
    }

    if (vertDeg < AppConstants.fullSphereMinVerticalDeg) {
      notes.add(
        'Vertical angular span is ${vertDeg.toStringAsFixed(1)}° (< 165°); zenith/nadir polar regions remain blank.',
      );
    }

    if (!wrapChecked) {
      notes.add(
        'Horizontal wraparound continuity could not be verified because left/right seam edges (±180°) do not both contain stitched coverage.',
      );
    } else if (!wrapPassed) {
      notes.add(
        'Horizontal wraparound seam discontinuity detected (mean RGB edge delta ${wrapDiff.toStringAsFixed(1)} > ${AppConstants.maxWraparoundMeanEdgeDiff.toStringAsFixed(0)}).',
      );
    } else {
      notes.add(
        'Horizontal wraparound continuity verified (mean seam RGB delta ${wrapDiff.toStringAsFixed(1)}).',
      );
    }

    // Strict honesty rule (Phase E): a 2:1 image is ONLY marked as a complete sphere
    // when capture mode, coverage angles, blank area, and wraparound ALL pass.
    final isCompleteSphere = matchesTwoToOne &&
        captureMode.supportsFullSphereCoverage &&
        horizDeg >= AppConstants.fullSphereMinHorizontalDeg &&
        vertDeg >= AppConstants.fullSphereMinVerticalDeg &&
        missingRatio <= AppConstants.fullSphereMaxMissingAreaRatio &&
        wrapPassed;

    final CoverageClassification classification;
    if (!matchesTwoToOne) {
      classification = CoverageClassification.invalid;
    } else if (isCompleteSphere) {
      classification = CoverageClassification.completeSphere;
    } else if (horizDeg >= AppConstants.horizontal360MinHorizontalDeg) {
      classification = CoverageClassification.horizontal360Only;
    } else {
      classification = CoverageClassification.partialPanorama;
    }

    return EquirectangularValidation(
      isValidImage: true,
      width: w,
      height: h,
      aspectRatio: aspect,
      matchesTwoToOneRatio: matchesTwoToOne,
      horizontalCoverageDeg: horizDeg,
      verticalCoverageDeg: vertDeg,
      missingAreaRatio: missingRatio,
      wraparoundChecked: wrapChecked,
      wraparoundContinuityPassed: wrapPassed,
      wraparoundMeanEdgeDiff: wrapDiff,
      isCompleteSphere: isCompleteSphere,
      coverageClassification: classification,
      notes: notes,
    );
  }

  _PixelScanResult _inspectDecodedImage(img.Image image) {
    final w = image.width;
    final h = image.height;
    // Sample every pixel (or stride 2 for huge canvases) to estimate blank black padding.
    final stride = w > 2048 ? 2 : 1;
    final sampledCols = (w + stride - 1) ~/ stride;
    final sampledRows = (h + stride - 1) ~/ stride;
    final colCovered = List<bool>.filled(sampledCols, false);
    final rowCovered = List<bool>.filled(sampledRows, false);
    var coveredCount = 0;
    var totalSamples = 0;

    bool isNonBlank(img.Pixel px) => px.r > 3 || px.g > 3 || px.b > 3;

    for (var sy = 0; sy < sampledRows; sy++) {
      final y = sy * stride;
      for (var sx = 0; sx < sampledCols; sx++) {
        final x = sx * stride;
        totalSamples++;
        if (isNonBlank(image.getPixel(x, y))) {
          coveredCount++;
          colCovered[sx] = true;
          rowCovered[sy] = true;
        }
      }
    }

    final coveredCols = colCovered.where((c) => c).length;
    final coveredRows = rowCovered.where((r) => r).length;

    // Direct wraparound seam inspection on x = 0 vs x = w - 1.
    var seamRows = 0;
    var seamDiffSum = 0.0;
    for (var y = 0; y < h; y++) {
      final left = image.getPixel(0, y);
      final right = image.getPixel(w - 1, y);
      if (isNonBlank(left) && isNonBlank(right)) {
        seamRows++;
        final dr = (left.r - right.r).abs();
        final dg = (left.g - right.g).abs();
        final db = (left.b - right.b).abs();
        seamDiffSum += (dr + dg + db) / 3.0;
      }
    }

    final minSeamRows = math.max(8, (h * 0.10).round());
    final wrapChecked = seamRows >= minSeamRows;
    final wrapMeanDiff = wrapChecked ? (seamDiffSum / seamRows) : 255.0;

    return _PixelScanResult(
      horizontalCoverageDeg: (coveredCols / sampledCols) * 360.0,
      verticalCoverageDeg: (coveredRows / sampledRows) * 180.0,
      missingAreaRatio:
          totalSamples == 0 ? 1.0 : 1.0 - (coveredCount / totalSamples),
      wraparoundChecked: wrapChecked,
      wraparoundMeanEdgeDiff: wrapMeanDiff,
    );
  }
}

class _PixelScanResult {
  const _PixelScanResult({
    required this.horizontalCoverageDeg,
    required this.verticalCoverageDeg,
    required this.missingAreaRatio,
    required this.wraparoundChecked,
    required this.wraparoundMeanEdgeDiff,
  });

  final double horizontalCoverageDeg;
  final double verticalCoverageDeg;
  final double missingAreaRatio;
  final bool wraparoundChecked;
  final double wraparoundMeanEdgeDiff;
}
