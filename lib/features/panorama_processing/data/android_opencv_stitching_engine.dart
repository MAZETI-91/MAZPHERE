import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/models/panorama_models.dart';
import '../domain/panorama_stitching_engine.dart';
import '../domain/stitching_models.dart';

/// Bridges Flutter to the native Android Kotlin OpenCV 4.12.0 spherical stitcher
/// over [AppConstants.stitcherMethodChannel].
class AndroidOpenCvStitchingEngine implements PanoramaStitchingEngine {
  AndroidOpenCvStitchingEngine({
    MethodChannel? methodChannel,
    EventChannel? progressChannel,
  })  : _methodChannel =
            methodChannel ?? const MethodChannel(AppConstants.stitcherMethodChannel),
        _progressChannel =
            progressChannel ?? const EventChannel(AppConstants.stitcherProgressChannel);

  final MethodChannel _methodChannel;
  final EventChannel _progressChannel;

  @override
  String get engineId => 'android_opencv_4.12_spherical_v2';

  @override
  Future<bool> isAvailable() async {
    if (!Platform.isAndroid) return false;
    try {
      final result =
          await _methodChannel.invokeMapMethod<String, dynamic>('checkEngineReady');
      return result?['ready'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<RawStitchOutput> stitch(
    StitchingRequest request, {
    void Function(StitchingProgress progress)? onProgress,
  }) async {
    StreamSubscription<dynamic>? progressSub;
    try {
      if (onProgress != null) {
        progressSub = _progressChannel.receiveBroadcastStream().listen(
          (event) {
            if (event is Map) {
              final stageStr = event['stage']?.toString() ?? 'processing';
              final prog = (event['progress'] as num?)?.toDouble() ?? 0.0;
              final msg = event['message']?.toString() ?? '';
              onProgress(
                StitchingProgress(
                  stage: StitchingStage.fromWireName(stageStr),
                  progress: prog.clamp(0.0, 1.0),
                  message: msg,
                ),
              );
            }
          },
          onError: (_) {},
        );
      }

      final priorFov = request.session.frames.isNotEmpty
          ? request.session.frames.first.horizontalFovDeg
          : AppConstants.defaultHorizontalFovDeg;

      final response = await _methodChannel.invokeMapMethod<String, dynamic>(
        'stitchPanorama',
        <String, dynamic>{
          'imagePaths': request.session.frames.map((f) => f.filePath).toList(),
          'frameYawsDeg': request.session.frames.map((f) => f.yawDeg).toList(),
          'framePitchesDeg':
              request.session.frames.map((f) => f.pitchDeg).toList(),
          'equirectangularOutputPath': request.equirectangularOutputPath,
          'croppedOutputPath': request.croppedOutputPath,
          'equirectangularWidth': request.equirectangularWidth,
          'maxWorkingLongEdge': request.maxWorkingLongEdge,
          'priorHorizontalFovDeg': priorFov,
        },
      );

      if (response == null) {
        return RawStitchOutput(
          status: StitchingStatus.failed,
          engineUsed: engineId,
          sourceFrameCount: request.session.frames.length,
          alignedFrameCount: 0,
          failedFrameIndices: List<int>.generate(
            request.session.frames.length,
            (i) => i,
          ),
          processingDurationMs: 0,
          errorCode: 'EMPTY_NATIVE_RESPONSE',
          errorStage: 'platform_bridge',
          errorMessage: 'Native Android stitcher returned an empty response.',
        );
      }

      final status = StitchingStatus.fromName(
        response['status']?.toString() ?? 'failed',
      );
      final rawDiags = Map<String, dynamic>.from(
        response['diagnostics'] as Map? ?? const {},
      );
      final rawPairsList = (response['pairDiagnostics'] as List<dynamic>?) ??
          (rawDiags['pairDiagnostics'] as List<dynamic>?) ??
          const [];
      final parsedPairs = rawPairsList
          .whereType<Map>()
          .map(
            (m) => PairOverlapDiagnostic.fromJson(
              Map<String, dynamic>.from(m),
            ),
          )
          .toList();

      return RawStitchOutput(
        status: status,
        engineUsed: response['engineUsed']?.toString() ?? engineId,
        sourceFrameCount:
            (response['sourceFrameCount'] as num?)?.toInt() ??
                request.session.frames.length,
        alignedFrameCount:
            (response['alignedFrameCount'] as num?)?.toInt() ?? 0,
        failedFrameIndices:
            (response['failedFrameIndices'] as List<dynamic>? ?? const [])
                .map((e) => (e as num).toInt())
                .toList(),
        processingDurationMs:
            (response['processingDurationMs'] as num?)?.toInt() ?? 0,
        equirectangularPath: response['equirectangularPath']?.toString(),
        croppedPreviewPath: response['croppedPreviewPath']?.toString(),
        width: (response['width'] as num?)?.toInt() ?? 0,
        height: (response['height'] as num?)?.toInt() ?? 0,
        fileSizeBytes: (response['fileSizeBytes'] as num?)?.toInt() ?? 0,
        estimatedFocalLengthPx:
            (response['estimatedFocalLengthPx'] as num?)?.toDouble() ?? 0.0,
        horizontalCoverageDeg:
            (response['horizontalCoverageDeg'] as num?)?.toDouble() ?? 0.0,
        verticalCoverageDeg:
            (response['verticalCoverageDeg'] as num?)?.toDouble() ?? 0.0,
        missingAreaRatio:
            (response['missingAreaRatio'] as num?)?.toDouble() ?? 1.0,
        wraparoundChecked: response['wraparoundChecked'] as bool? ?? false,
        wraparoundMeanEdgeDiff:
            (response['wraparoundMeanEdgeDiff'] as num?)?.toDouble() ?? 255.0,
        connectedComponentCount:
            (response['connectedComponentCount'] as num?)?.toInt() ??
                (rawDiags['connectedComponentCount'] as num?)?.toInt() ??
                1,
        pairDiagnostics: parsedPairs,
        errorCode: response['errorCode']?.toString(),
        errorStage: response['errorStage']?.toString(),
        errorMessage: response['errorMessage']?.toString(),
        diagnostics: rawDiags,
      );
    } on PlatformException catch (e) {
      return RawStitchOutput(
        status: StitchingStatus.failed,
        engineUsed: engineId,
        sourceFrameCount: request.session.frames.length,
        alignedFrameCount: 0,
        failedFrameIndices:
            List<int>.generate(request.session.frames.length, (i) => i),
        processingDurationMs: 0,
        errorCode: e.code,
        errorStage: 'platform_bridge',
        errorMessage: e.message ?? 'Native Android stitching error.',
      );
    } finally {
      await progressSub?.cancel();
    }
  }
}
