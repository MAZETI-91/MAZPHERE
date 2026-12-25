import 'capture_models.dart';

/// Honest three-way classification required by Milestone 1 Phase D.
enum StitchingStatus {
  success('Success', 'All source frames aligned and blended.'),
  partial(
    'Partial Panorama',
    'A subset of frames aligned cleanly; uncovered or unmatched regions remain.',
  ),
  failed('Failed', 'Stitching could not align frames reliably.');

  const StitchingStatus(this.label, this.summary);

  final String label;
  final String summary;

  static StitchingStatus fromName(String name) {
    return StitchingStatus.values.firstWhere(
      (s) => s.name == name,
      orElse: () => StitchingStatus.failed,
    );
  }
}

/// Honest spherical coverage classification required by Milestone 1 Phase E.
/// A 2:1 image never automatically claims [completeSphere].
enum CoverageClassification {
  completeSphere(
    'Complete 360° Sphere',
    'Meets 2:1 equirectangular ratio, ≥350° horizontal × ≥165° vertical coverage, <5% blank area, and continuous wraparound.',
  ),
  horizontal360Only(
    '360° Horizontal Band (Partial Sphere)',
    'Covers a full 360° horizon ring with 2:1 equirectangular canvas, but upper/lower spherical caps are uncovered.',
  ),
  partialPanorama(
    'Partial Equirectangular Panorama',
    'Projected onto a 2:1 equirectangular canvas with documented uncovered angular sectors.',
  ),
  invalid(
    'Invalid Output',
    'Output failed image or equirectangular validation checks.',
  );

  const CoverageClassification(this.label, this.description);

  final String label;
  final String description;

  static CoverageClassification fromName(String name) {
    return CoverageClassification.values.firstWhere(
      (c) => c.name == name,
      orElse: () => CoverageClassification.invalid,
    );
  }
}

/// Diagnostic classification for an adjacent or candidate image pair (Milestone 1.1 Task C).
enum OverlapDiagnosticCategory {
  aligned('Aligned'),
  insufficientAngularOverlap('Insufficient Angular Overlap'),
  insufficientTexture('Insufficient Image Texture'),
  excessiveParallax('Excessive Parallax / Motion'),
  incorrectOrientationEstimate('Orientation Estimate Mismatch'),
  featureMatchingFailed('Feature Matching Failure');

  const OverlapDiagnosticCategory(this.label);

  final String label;

  static OverlapDiagnosticCategory fromName(String? name) {
    return OverlapDiagnosticCategory.values.firstWhere(
      (c) => c.name == name,
      orElse: () => OverlapDiagnosticCategory.featureMatchingFailed,
    );
  }
}

/// Detailed per-pair feature matching, RANSAC, and overlap diagnostic record.
class PairOverlapDiagnostic {
  const PairOverlapDiagnostic({
    required this.frameIndexA,
    required this.frameIndexB,
    required this.detectorUsed,
    required this.featuresA,
    required this.featuresB,
    required this.descriptorMatches,
    required this.ransacInliers,
    required this.inlierRatio,
    required this.estimatedOverlapConfidence,
    required this.aligned,
    required this.category,
    required this.note,
    this.imuAngularSeparationDeg,
    this.visualAngularSeparationDeg,
    this.reprojectionErrorPx,
  });

  final int frameIndexA;
  final int frameIndexB;
  final String detectorUsed;
  final int featuresA;
  final int featuresB;
  final int descriptorMatches;
  final int ransacInliers;
  final double inlierRatio;
  final double? imuAngularSeparationDeg;
  final double? visualAngularSeparationDeg;
  final double estimatedOverlapConfidence;
  final double? reprojectionErrorPx;
  final bool aligned;
  final OverlapDiagnosticCategory category;
  final String note;

  Map<String, dynamic> toJson() => {
        'frameIndexA': frameIndexA,
        'frameIndexB': frameIndexB,
        'detectorUsed': detectorUsed,
        'featuresA': featuresA,
        'featuresB': featuresB,
        'descriptorMatches': descriptorMatches,
        'ransacInliers': ransacInliers,
        'inlierRatio': inlierRatio,
        'imuAngularSeparationDeg': imuAngularSeparationDeg,
        'visualAngularSeparationDeg': visualAngularSeparationDeg,
        'estimatedOverlapConfidence': estimatedOverlapConfidence,
        'reprojectionErrorPx': reprojectionErrorPx,
        'aligned': aligned,
        'category': category.name,
        'note': note,
      };

  factory PairOverlapDiagnostic.fromJson(Map<String, dynamic> json) =>
      PairOverlapDiagnostic(
        frameIndexA: (json['frameIndexA'] as num?)?.toInt() ?? 0,
        frameIndexB: (json['frameIndexB'] as num?)?.toInt() ?? 0,
        detectorUsed: json['detectorUsed']?.toString() ?? 'unknown',
        featuresA: (json['featuresA'] as num?)?.toInt() ?? 0,
        featuresB: (json['featuresB'] as num?)?.toInt() ?? 0,
        descriptorMatches: (json['descriptorMatches'] as num?)?.toInt() ?? 0,
        ransacInliers: (json['ransacInliers'] as num?)?.toInt() ?? 0,
        inlierRatio: (json['inlierRatio'] as num?)?.toDouble() ?? 0.0,
        imuAngularSeparationDeg:
            (json['imuAngularSeparationDeg'] as num?)?.toDouble(),
        visualAngularSeparationDeg:
            (json['visualAngularSeparationDeg'] as num?)?.toDouble(),
        estimatedOverlapConfidence:
            (json['estimatedOverlapConfidence'] as num?)?.toDouble() ?? 0.0,
        reprojectionErrorPx:
            (json['reprojectionErrorPx'] as num?)?.toDouble(),
        aligned: json['aligned'] as bool? ?? false,
        category: OverlapDiagnosticCategory.fromName(
          json['category']?.toString(),
        ),
        note: json['note']?.toString() ?? '',
      );
}

/// Validation report for an exported equirectangular panorama image.
class EquirectangularValidation {
  const EquirectangularValidation({
    required this.isValidImage,
    required this.width,
    required this.height,
    required this.aspectRatio,
    required this.matchesTwoToOneRatio,
    required this.horizontalCoverageDeg,
    required this.verticalCoverageDeg,
    required this.missingAreaRatio,
    required this.wraparoundChecked,
    required this.wraparoundContinuityPassed,
    required this.wraparoundMeanEdgeDiff,
    required this.isCompleteSphere,
    required this.coverageClassification,
    required this.notes,
  });

  final bool isValidImage;
  final int width;
  final int height;
  final double aspectRatio;
  final bool matchesTwoToOneRatio;
  final double horizontalCoverageDeg;
  final double verticalCoverageDeg;
  final double missingAreaRatio;
  final bool wraparoundChecked;
  final bool wraparoundContinuityPassed;
  final double wraparoundMeanEdgeDiff;
  final bool isCompleteSphere;
  final CoverageClassification coverageClassification;
  final List<String> notes;

  Map<String, dynamic> toJson() => {
        'isValidImage': isValidImage,
        'width': width,
        'height': height,
        'aspectRatio': aspectRatio,
        'matchesTwoToOneRatio': matchesTwoToOneRatio,
        'horizontalCoverageDeg': horizontalCoverageDeg,
        'verticalCoverageDeg': verticalCoverageDeg,
        'missingAreaRatio': missingAreaRatio,
        'wraparoundChecked': wraparoundChecked,
        'wraparoundContinuityPassed': wraparoundContinuityPassed,
        'wraparoundMeanEdgeDiff': wraparoundMeanEdgeDiff,
        'isCompleteSphere': isCompleteSphere,
        'coverageClassification': coverageClassification.name,
        'notes': notes,
      };

  factory EquirectangularValidation.fromJson(Map<String, dynamic> json) =>
      EquirectangularValidation(
        isValidImage: json['isValidImage'] as bool? ?? false,
        width: (json['width'] as num?)?.toInt() ?? 0,
        height: (json['height'] as num?)?.toInt() ?? 0,
        aspectRatio: (json['aspectRatio'] as num?)?.toDouble() ?? 0.0,
        matchesTwoToOneRatio: json['matchesTwoToOneRatio'] as bool? ?? false,
        horizontalCoverageDeg:
            (json['horizontalCoverageDeg'] as num?)?.toDouble() ?? 0.0,
        verticalCoverageDeg:
            (json['verticalCoverageDeg'] as num?)?.toDouble() ?? 0.0,
        missingAreaRatio:
            (json['missingAreaRatio'] as num?)?.toDouble() ?? 1.0,
        wraparoundChecked: json['wraparoundChecked'] as bool? ?? false,
        wraparoundContinuityPassed:
            json['wraparoundContinuityPassed'] as bool? ?? false,
        wraparoundMeanEdgeDiff:
            (json['wraparoundMeanEdgeDiff'] as num?)?.toDouble() ?? 255.0,
        isCompleteSphere: json['isCompleteSphere'] as bool? ?? false,
        coverageClassification: CoverageClassification.fromName(
          json['coverageClassification'] as String? ?? 'invalid',
        ),
        notes: (json['notes'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
      );
}

/// Persistent metadata stored alongside each generated panorama.
class PanoramaMetadata {
  const PanoramaMetadata({
    required this.id,
    required this.sessionId,
    required this.createdAt,
    required this.status,
    required this.engineUsed,
    required this.captureMode,
    required this.equirectangularPath,
    this.croppedPreviewPath,
    required this.sourceFrameCount,
    required this.alignedFrameCount,
    required this.failedFrameIndices,
    required this.width,
    required this.height,
    required this.fileSizeBytes,
    required this.processingDurationMs,
    required this.estimatedFocalLengthPx,
    required this.validation,
    this.connectedComponentCount = 1,
    this.pairDiagnostics = const <PairOverlapDiagnostic>[],
    this.diagnostics = const <String, dynamic>{},
  });

  final String id;
  final String sessionId;
  final DateTime createdAt;
  final StitchingStatus status;
  final String engineUsed;
  final CaptureMode captureMode;
  final String equirectangularPath;
  final String? croppedPreviewPath;
  final int sourceFrameCount;
  final int alignedFrameCount;
  final List<int> failedFrameIndices;
  final int width;
  final int height;
  final int fileSizeBytes;
  final int processingDurationMs;
  final double estimatedFocalLengthPx;
  final EquirectangularValidation validation;
  final int connectedComponentCount;
  final List<PairOverlapDiagnostic> pairDiagnostics;
  final Map<String, dynamic> diagnostics;

  Map<String, dynamic> toJson() => {
        'id': id,
        'sessionId': sessionId,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'status': status.name,
        'engineUsed': engineUsed,
        'captureMode': captureMode.id,
        'equirectangularPath': equirectangularPath,
        'croppedPreviewPath': croppedPreviewPath,
        'sourceFrameCount': sourceFrameCount,
        'alignedFrameCount': alignedFrameCount,
        'failedFrameIndices': failedFrameIndices,
        'width': width,
        'height': height,
        'fileSizeBytes': fileSizeBytes,
        'processingDurationMs': processingDurationMs,
        'estimatedFocalLengthPx': estimatedFocalLengthPx,
        'validation': validation.toJson(),
        'connectedComponentCount': connectedComponentCount,
        'pairDiagnostics': pairDiagnostics.map((d) => d.toJson()).toList(),
        'diagnostics': diagnostics,
      };

  factory PanoramaMetadata.fromJson(Map<String, dynamic> json) =>
      PanoramaMetadata(
        id: json['id'] as String,
        sessionId: json['sessionId'] as String,
        createdAt: DateTime.parse(json['createdAt'] as String),
        status: StitchingStatus.fromName(json['status'] as String? ?? 'failed'),
        engineUsed: json['engineUsed'] as String? ?? 'unknown',
        captureMode: CaptureMode.fromId(json['captureMode'] as String? ?? ''),
        equirectangularPath: json['equirectangularPath'] as String,
        croppedPreviewPath: json['croppedPreviewPath'] as String?,
        sourceFrameCount: (json['sourceFrameCount'] as num).toInt(),
        alignedFrameCount: (json['alignedFrameCount'] as num).toInt(),
        failedFrameIndices:
            (json['failedFrameIndices'] as List<dynamic>? ?? const [])
                .map((e) => (e as num).toInt())
                .toList(),
        width: (json['width'] as num).toInt(),
        height: (json['height'] as num).toInt(),
        fileSizeBytes: (json['fileSizeBytes'] as num).toInt(),
        processingDurationMs: (json['processingDurationMs'] as num).toInt(),
        estimatedFocalLengthPx:
            (json['estimatedFocalLengthPx'] as num?)?.toDouble() ?? 0.0,
        validation: EquirectangularValidation.fromJson(
          json['validation'] as Map<String, dynamic>,
        ),
        connectedComponentCount:
            (json['connectedComponentCount'] as num?)?.toInt() ?? 1,
        pairDiagnostics:
            (json['pairDiagnostics'] as List<dynamic>? ?? const [])
                .map(
                  (e) => PairOverlapDiagnostic.fromJson(
                    Map<String, dynamic>.from(e as Map),
                  ),
                )
                .toList(),
        diagnostics: Map<String, dynamic>.from(
          json['diagnostics'] as Map? ?? const {},
        ),
      );
}
