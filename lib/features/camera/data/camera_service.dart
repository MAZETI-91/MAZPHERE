import 'dart:io';

import 'package:camera/camera.dart';
import 'package:image/image.dart' as img;

import '../../../core/constants/app_constants.dart';
import '../../../core/errors/app_failure.dart';
import '../domain/camera_repository.dart';

/// Camera hardware service wrapping Flutter's official `camera` plugin.
/// Configured specifically for panorama stability (flash off, optional AE/AF lock).
class FlutterCameraService implements CameraGateway {
  CameraController? _controller;
  bool _isExposureLocked = false;

  @override
  bool get isInitialized => _controller?.value.isInitialized ?? false;

  @override
  CameraController? get controller => _controller;

  @override
  bool get isExposureLocked => _isExposureLocked;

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
      } catch (_) {
        // Some devices/emulators do not expose flash controls.
      }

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
      final decoded = img.decodeImage(bytes);
      final width = decoded?.width ?? 0;
      final height = decoded?.height ?? 0;

      final isLandscape = width > height;
      final hFov = isLandscape
          ? AppConstants.defaultVerticalFovDeg
          : AppConstants.defaultHorizontalFovDeg;
      final vFov = isLandscape
          ? AppConstants.defaultHorizontalFovDeg
          : AppConstants.defaultVerticalFovDeg;

      return CameraCaptureResult(
        tempFile: tempFile,
        width: width,
        height: height,
        capturedAt: DateTime.now().toUtc(),
        estimatedHorizontalFovDeg: hFov,
        estimatedVerticalFovDeg: vFov,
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
