import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:image/image.dart' as img;

import '../../../core/errors/app_failure.dart';
import '../../../core/models/camera_calibration.dart';
import '../domain/camera_repository.dart';
import 'camera_calibration_service.dart';

/// Camera hardware service wrapping Flutter's official `camera` plugin.
///
/// Milestone 1.1 upgrades:
/// - Queries native Android Camera2 characteristics for actual optical FOV.
/// - Applies EXIF orientation inspection when reporting upright dimensions and
///   portrait/landscape FOV mapping (fixing raw landscape-buffer mismatch).
/// - Computes lightweight mean luminance and visual texture richness telemetry
///   without ever modifying original captured files.
class FlutterCameraService implements CameraGateway {
  FlutterCameraService({CameraCalibrationGateway? calibrationGateway})
      : _calibrationGateway =
            calibrationGateway ?? PlatformCameraCalibrationService();

  final CameraCalibrationGateway _calibrationGateway;

  CameraController? _controller;
  bool _isExposureLocked = false;
  CameraCalibrationInfo _calibration = CameraCalibrationInfo.fallback();

  @override
  bool get isInitialized => _controller?.value.isInitialized ?? false;

  @override
  CameraController? get controller => _controller;

  @override
  bool get isExposureLocked => _isExposureLocked;

  @override
  CameraCalibrationInfo get calibration => _calibration;

  @override
  double get previewAspectRatio {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return 3 / 4;
    final ratio = ctrl.value.aspectRatio;
    return ratio > 0 ? ratio : 3 / 4;
  }

  @override
  Future<void> initialize({
    ResolutionPreset preset = ResolutionPreset.high,
    bool preferBackCamera = true,
  }) async {
    await dispose();
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw const CameraFailure(
          code: 'NO_CAMERA_AVAILABLE',
          message: 'No usable camera hardware was detected on this device.',
          isRecoverable: false,
        );
      }

      final preferredDirection = preferBackCamera
          ? CameraLensDirection.back
          : CameraLensDirection.front;

      final selected = cameras.firstWhere(
        (c) => c.lensDirection == preferredDirection,
        orElse: () => cameras.first,
      );

      _calibration = await _calibrationGateway.loadCalibration(
        preferBackCamera: selected.lensDirection == CameraLensDirection.back,
      );

      final ctrl = CameraController(
        selected,
        preset,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );
      await ctrl.initialize();

      // Flash causes severe uneven exposure seams in panoramic captures.
      try {
        await ctrl.setFlashMode(FlashMode.off);
      } catch (_) {}

      _controller = ctrl;
      _isExposureLocked = false;
    } on CameraFailure {
      rethrow;
    } on CameraException catch (e) {
      throw CameraFailure(
        code: e.code,
        message: e.description ?? 'Camera initialization failed (${e.code}).',
        technicalDetails: e.toString(),
      );
    } catch (e) {
      throw CameraFailure(
        code: 'CAMERA_INIT_ERROR',
        message: 'Unexpected error while initializing camera.',
        technicalDetails: e.toString(),
      );
    }
  }

  @override
  Future<CameraCaptureResult> capturePhoto() async {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) {
      throw const CameraFailure(
        code: 'CAMERA_NOT_INITIALIZED',
        message: 'Camera must be initialized before capturing a photo.',
      );
    }
    if (ctrl.value.isTakingPicture) {
      throw const CameraFailure(
        code: 'CAMERA_BUSY',
        message: 'A capture is already in progress.',
      );
    }

    try {
      final xfile = await ctrl.takePicture();
      final tempFile = File(xfile.path);
      final bytes = await tempFile.readAsBytes();
      final rawDecoded = img.decodeImage(bytes);

      // Bake EXIF orientation ONLY on the in-memory inspection copy so upright
      // portrait/landscape dimensions & FOV mapping are accurate while the
      // raw JPEG on disk stays untouched.
      final oriented =
          rawDecoded != null ? img.bakeOrientation(rawDecoded) : null;
      final width = oriented?.width ?? 0;
      final height = oriented?.height ?? 0;
      final isLandscape = width > height;

      final hFov = _calibration.horizontalFovFor(isLandscape: isLandscape);
      final vFov = _calibration.verticalFovFor(isLandscape: isLandscape);
      final metrics =
          oriented != null ? _estimateLuminanceAndTexture(oriented) : null;

      return CameraCaptureResult(
        tempFile: tempFile,
        width: width,
        height: height,
        capturedAt: DateTime.now().toUtc(),
        estimatedHorizontalFovDeg: hFov,
        estimatedVerticalFovDeg: vFov,
        cameraOrientation: isLandscape ? 'landscape' : 'portrait',
        fovSource: _calibration.source,
        exposureLocked: _isExposureLocked,
        meanLuminance: metrics?.meanLuminance,
        textureScore: metrics?.textureScore,
        exposureInfo: {
          'exposureLocked': _isExposureLocked,
          if (metrics != null) 'meanLuminance': metrics.meanLuminance,
          if (metrics != null) 'textureScore': metrics.textureScore,
          if (_calibration.focalLengthMm != null)
            'focalLengthMm': _calibration.focalLengthMm,
          'fovSource': _calibration.source,
        },
      );
    } on CameraException catch (e) {
      throw CameraFailure(
        code: e.code,
        message: e.description ?? 'Failed to capture photograph (${e.code}).',
        technicalDetails: e.toString(),
      );
    } catch (e) {
      throw CameraFailure(
        code: 'CAPTURE_ERROR',
        message: 'Failed to save captured photograph.',
        technicalDetails: e.toString(),
      );
    }
  }

  /// Fast subsampled luminance & gradient-magnitude richness score (~2 ms).
  ({double meanLuminance, double textureScore}) _estimateLuminanceAndTexture(
    img.Image image,
  ) {
    final step = math.max(1, math.min(image.width, image.height) ~/ 96);
    var lumaSum = 0.0;
    var gradSum = 0.0;
    var samples = 0;

    for (var y = step; y < image.height - step; y += step) {
      for (var x = step; x < image.width - step; x += step) {
        final c = image.getPixel(x, y);
        final r = image.getPixel(x + step, y);
        final d = image.getPixel(x, y + step);
        final lc = 0.299 * c.r + 0.587 * c.g + 0.114 * c.b;
        final lr = 0.299 * r.r + 0.587 * r.g + 0.114 * r.b;
        final ld = 0.299 * d.r + 0.587 * d.g + 0.114 * d.b;
        lumaSum += lc;
        gradSum += (lr - lc).abs() + (ld - lc).abs();
        samples++;
      }
    }
    if (samples == 0) return (meanLuminance: 128.0, textureScore: 0.5);
    final meanLuma = lumaSum / samples;
    final meanGrad = gradSum / samples;
    // Normalize gradient magnitude into [0, 1] where >= 26 average delta => rich texture (1.0).
    return (
      meanLuminance: meanLuma,
      textureScore: (meanGrad / 26.0).clamp(0.0, 1.0),
    );
  }

  @override
  Future<void> setExposureAndFocusLock(bool locked) async {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    try {
      await ctrl.setExposureMode(
        locked ? ExposureMode.locked : ExposureMode.auto,
      );
      await ctrl.setFocusMode(locked ? FocusMode.locked : FocusMode.auto);
      _isExposureLocked = locked;
    } catch (_) {
      // Not all Android Camera2 HALs support locked exposure/focus.
    }
  }

  @override
  Future<void> dispose() async {
    final ctrl = _controller;
    _controller = null;
    _isExposureLocked = false;
    if (ctrl != null) {
      await ctrl.dispose();
    }
  }
}
