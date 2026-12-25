import 'dart:io';

import '../../../core/constants/app_constants.dart';
import '../../../core/errors/app_failure.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/models/panorama_models.dart';
import '../../gallery/domain/storage_repository.dart';
import '../domain/equirectangular_validator.dart';
import '../domain/panorama_stitching_engine.dart';
import '../domain/stitching_models.dart';

/// Coordinates end-to-end stitching jobs:
/// - Selects primary native engine (Android OpenCV) or portable Dart fallback
/// - Persists session processing status so crashes can be detected & recovered
/// - Isolates temporary files from source photos & completed panoramas
/// - Validates exported 2:1 equirectangular output on disk before marking complete
class StitchingCoordinator {
  StitchingCoordinator({
    required StorageRepository storageRepository,
    required PanoramaStitchingEngine primaryEngine,
    PanoramaStitchingEngine? fallbackEngine,
    EquirectangularValidator validator = const EquirectangularValidator(),
  })  : _storage = storageRepository,
        _primaryEngine = primaryEngine,
        _fallbackEngine = fallbackEngine,
        _validator = validator;

  final StorageRepository _storage;
  final PanoramaStitchingEngine _primaryEngine;
  final PanoramaStitchingEngine? _fallbackEngine;
  final EquirectangularValidator _validator;

  Future<PanoramaStitchingEngine> resolveActiveEngine() async {
    if (await _primaryEngine.isAvailable()) {
      return _primaryEngine;
    }
    if (_fallbackEngine != null && await _fallbackEngine.isAvailable()) {
      return _fallbackEngine;
    }
    return _primaryEngine;
  }

  Future<StitchingJobResult> processSession(
    CaptureSession session, {
    int equirectangularWidth = AppConstants.defaultEquirectangularWidth,
    int maxWorkingLongEdge = AppConstants.maxWorkingFrameLongEdge,
    void Function(StitchingProgress progress)? onProgress,
  }) async {
    await _storage.initialize();

    if (session.frames.length < AppConstants.minSourceImagesForStitching) {
      final failure = StitchingFailure(
        code: 'INSUFFICIENT_FRAMES',
        stage: 'validation',
        message:
            'At least ${AppConstants.minSourceImagesForStitching} source frames are needed to stitch a panorama.',
      );
      await _storage.updateSession(
        session.copyWith(
          status: SessionStatus.failed,
          lastError: failure.message,
        ),
      );
      return StitchingJobResult(status: StitchingStatus.failed, failure: failure);
    }

    // Mark session as processing so interrupted crashes are detectable on next launch.
    var activeSession = await _storage.updateSession(
      session.copyWith(
        status: SessionStatus.processing,
        clearLastError: true,
      ),
    );

    final jobId = 'job_${session.id}_${DateTime.now().millisecondsSinceEpoch}';
    await _storage.createTempWorkDir(jobId);

    final outputPaths = await _storage.allocatePanoramaOutputPaths();

    try {
      onProgress?.call(
        const StitchingProgress(
          stage: StitchingStage.initializing,
          progress: 0.03,
          message: 'Selecting panorama stitching engine...',
        ),
      );

      final engine = await resolveActiveEngine();
      final raw = await engine.stitch(
        StitchingRequest(
          session: activeSession,
          equirectangularOutputPath: outputPaths.equirectangularPath,
          croppedOutputPath: outputPaths.croppedPath,
          equirectangularWidth: equirectangularWidth,
          maxWorkingLongEdge: maxWorkingLongEdge,
        ),
        onProgress: onProgress,
      );

      if (raw.status == StitchingStatus.failed ||
          raw.equirectangularPath == null) {
        // Remove empty output folder on failure; NEVER delete original raw frames.
        if (await outputPaths.panoramaDir.exists()) {
          await outputPaths.panoramaDir.delete(recursive: true);
        }
        final failure = StitchingFailure(
          code: raw.errorCode ?? 'STITCHING_FAILED',
          stage: raw.errorStage ?? 'alignment',
          message:
              raw.errorMessage ?? 'Panorama stitching could not align images.',
          diagnostics: raw.diagnostics,
        );
        await _storage.updateSession(
          activeSession.copyWith(
            status: SessionStatus.failed,
            lastError: failure.message,
          ),
        );
        return StitchingJobResult(
          status: StitchingStatus.failed,
          failure: failure,
        );
      }

      // Stage 9b: Independent disk-level equirectangular validation.
      onProgress?.call(
        const StitchingProgress(
          stage: StitchingStage.validatingOutput,
          progress: 0.96,
          message: 'Validating 2:1 equirectangular output & wraparound seam...',
        ),
      );

      final validation = await _validator.validate(
        imagePath: raw.equirectangularPath!,
        captureMode: activeSession.mode,
        reportedHorizontalCoverageDeg: raw.horizontalCoverageDeg,
        reportedVerticalCoverageDeg: raw.verticalCoverageDeg,
        reportedMissingAreaRatio: raw.missingAreaRatio,
        reportedWraparoundChecked: raw.wraparoundChecked,
        reportedWraparoundMeanEdgeDiff: raw.wraparoundMeanEdgeDiff,
      );

      if (!validation.isValidImage) {
        if (await outputPaths.panoramaDir.exists()) {
          await outputPaths.panoramaDir.delete(recursive: true);
        }
        final failure = StitchingFailure(
          code: 'INVALID_OUTPUT_IMAGE',
          stage: 'validating_output',
          message:
              'Exported panorama failed integrity validation: ${validation.notes.join(' ')}',
        );
        await _storage.updateSession(
          activeSession.copyWith(
            status: SessionStatus.failed,
            lastError: failure.message,
          ),
        );
        return StitchingJobResult(
          status: StitchingStatus.failed,
          failure: failure,
        );
      }

      // If capture mode requested full sphere but resulting coverage is not complete,
      // preserve honest partial status instead of misleadingly claiming complete success.
      var finalStatus = raw.status;
      if (finalStatus == StitchingStatus.success &&
          activeSession.mode.supportsFullSphereCoverage &&
          !validation.isCompleteSphere) {
        finalStatus = StitchingStatus.partial;
      }

      final eqFile = File(raw.equirectangularPath!);
      final metadata = PanoramaMetadata(
        id: outputPaths.panoramaId,
        sessionId: activeSession.id,
        createdAt: DateTime.now().toUtc(),
        status: finalStatus,
        engineUsed: raw.engineUsed,
        captureMode: activeSession.mode,
        equirectangularPath: raw.equirectangularPath!,
        croppedPreviewPath: raw.croppedPreviewPath,
        sourceFrameCount: raw.sourceFrameCount,
        alignedFrameCount: raw.alignedFrameCount,
        failedFrameIndices: raw.failedFrameIndices,
        width: validation.width,
        height: validation.height,
        fileSizeBytes: await eqFile.length(),
        processingDurationMs: raw.processingDurationMs,
        estimatedFocalLengthPx: raw.estimatedFocalLengthPx,
        validation: validation,
        connectedComponentCount: raw.connectedComponentCount,
        pairDiagnostics: raw.pairDiagnostics,
        diagnostics: raw.diagnostics,
      );

      await _storage.savePanoramaMetadata(metadata);
      activeSession = await _storage.updateSession(
        activeSession.copyWith(
          status: finalStatus == StitchingStatus.success
              ? SessionStatus.completed
              : SessionStatus.partialCompleted,
          outputPanoramaId: metadata.id,
          clearLastError: true,
        ),
      );

      onProgress?.call(
        StitchingProgress(
          stage: StitchingStage.completed,
          progress: 1.0,
          message: 'Panorama saved (${finalStatus.label}).',
        ),
      );

      return StitchingJobResult(status: finalStatus, metadata: metadata);
    } catch (e) {
      if (await outputPaths.panoramaDir.exists()) {
        try {
          await outputPaths.panoramaDir.delete(recursive: true);
        } catch (_) {}
      }
      final failure = StitchingFailure(
        code: 'COORDINATOR_EXCEPTION',
        stage: 'processing',
        message: 'Unexpected stitching failure occurred. Original photos are preserved.',
        technicalDetails: e.toString(),
      );
      await _storage.updateSession(
        activeSession.copyWith(
          status: SessionStatus.failed,
          lastError: failure.message,
        ),
      );
      return StitchingJobResult(
        status: StitchingStatus.failed,
        failure: failure,
      );
    } finally {
      await _storage.clearTempWorkDir(jobId);
    }
  }
}
