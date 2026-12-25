import '../../../core/errors/app_failure.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/models/panorama_models.dart';

enum StitchingStage {
  initializing('Initializing engine'),
  loading('Loading & orienting source frames'),
  validation('Validating image integrity'),
  featureDetection('Detecting visual features'),
  featureMatching('Matching overlapping regions'),
  alignment('Estimating 3D spherical alignment'),
  warpingAndBlending('Warping to equirectangular & blending'),
  exporting('Exporting equirectangular panorama'),
  validatingOutput('Validating 2:1 projection & wraparound'),
  completed('Completed'),
  failed('Failed');

  const StitchingStage(this.label);

  final String label;

  static StitchingStage fromWireName(String name) {
    return switch (name) {
      'initialization' || 'initializing' => StitchingStage.initializing,
      'loading' => StitchingStage.loading,
      'validation' => StitchingStage.validation,
      'feature_detection' || 'featureDetection' =>
        StitchingStage.featureDetection,
      'feature_matching' || 'featureMatching' => StitchingStage.featureMatching,
      'alignment' => StitchingStage.alignment,
      'warping_and_blending' || 'warpingAndBlending' =>
        StitchingStage.warpingAndBlending,
      'exporting' => StitchingStage.exporting,
      'validating_output' || 'validatingOutput' =>
        StitchingStage.validatingOutput,
      'completed' => StitchingStage.completed,
      _ => StitchingStage.failed,
    };
  }
}

class StitchingProgress {
  const StitchingProgress({
    required this.stage,
    required this.progress,
    required this.message,
  });

  final StitchingStage stage;
  final double progress;
  final String message;
}

class StitchingRequest {
  const StitchingRequest({
    required this.session,
    required this.equirectangularOutputPath,
    required this.croppedOutputPath,
    this.equirectangularWidth = 2048,
    this.maxWorkingLongEdge = 1280,
    this.jpegQuality = 93,
  });

  final CaptureSession session;
  final String equirectangularOutputPath;
  final String croppedOutputPath;
  final int equirectangularWidth;
  final int maxWorkingLongEdge;
  final int jpegQuality;
}

/// Low-level result returned by a stitching engine prior to final disk validation.
class RawStitchOutput {
  const RawStitchOutput({
    required this.status,
    required this.engineUsed,
    required this.sourceFrameCount,
    required this.alignedFrameCount,
    required this.failedFrameIndices,
    required this.processingDurationMs,
    this.equirectangularPath,
    this.croppedPreviewPath,
    this.width = 0,
    this.height = 0,
    this.fileSizeBytes = 0,
    this.estimatedFocalLengthPx = 0.0,
    this.horizontalCoverageDeg = 0.0,
    this.verticalCoverageDeg = 0.0,
    this.missingAreaRatio = 1.0,
    this.wraparoundChecked = false,
    this.wraparoundMeanEdgeDiff = 255.0,
    this.connectedComponentCount = 1,
    this.pairDiagnostics = const <PairOverlapDiagnostic>[],
    this.errorCode,
    this.errorStage,
    this.errorMessage,
    this.diagnostics = const <String, dynamic>{},
  });

  final StitchingStatus status;
  final String engineUsed;
  final int sourceFrameCount;
  final int alignedFrameCount;
  final List<int> failedFrameIndices;
  final int processingDurationMs;
  final String? equirectangularPath;
  final String? croppedPreviewPath;
  final int width;
  final int height;
  final int fileSizeBytes;
  final double estimatedFocalLengthPx;
  final double horizontalCoverageDeg;
  final double verticalCoverageDeg;
  final double missingAreaRatio;
  final bool wraparoundChecked;
  final double wraparoundMeanEdgeDiff;
  final int connectedComponentCount;
  final List<PairOverlapDiagnostic> pairDiagnostics;
  final String? errorCode;
  final String? errorStage;
  final String? errorMessage;
  final Map<String, dynamic> diagnostics;
}

/// Final user-facing outcome of the end-to-end stitching + validation job.
class StitchingJobResult {
  const StitchingJobResult({
    required this.status,
    this.metadata,
    this.failure,
  });

  final StitchingStatus status;
  final PanoramaMetadata? metadata;
  final StitchingFailure? failure;

  bool get hasOutput => metadata != null && status != StitchingStatus.failed;
}
