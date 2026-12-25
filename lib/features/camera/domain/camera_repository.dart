import 'dart:io';

import 'package:camera/camera.dart';

enum CameraPermissionState {
  unknown,
  granted,
  denied,
  permanentlyDenied,
  restricted,
}

enum CameraHardwareState {
  uninitialized,
  initializing,
  ready,
  capturing,
  permissionDenied,
  error,
}

/// Captures raw file output and estimated optical characteristics from the device camera.
class CameraCaptureResult {
  const CameraCaptureResult({
    required this.tempFile,
    required this.width,
    required this.height,
    required this.capturedAt,
    required this.estimatedHorizontalFovDeg,
    required this.estimatedVerticalFovDeg,
  });

  final File tempFile;
  final int width;
  final int height;
  final DateTime capturedAt;
  final double estimatedHorizontalFovDeg;
  final double estimatedVerticalFovDeg;
}

/// Abstract camera permission gateway for clean dependency injection and testing.
abstract class CameraPermissionGateway {
  Future<CameraPermissionState> checkCameraPermission();
  Future<CameraPermissionState> requestCameraPermission();
  Future<bool> openSystemAppSettings();
}

/// Abstract camera hardware controller gateway for testing and future platform adapters.
abstract class CameraGateway {
  bool get isInitialized;
  CameraController? get controller;
  bool get isExposureLocked;
  double get previewAspectRatio;

  Future<void> initialize({
    ResolutionPreset preset = ResolutionPreset.high,
    bool preferBackCamera = true,
  });

  Future<CameraCaptureResult> capturePhoto();

  Future<void> setExposureAndFocusLock(bool locked);

  Future<void> dispose();
}
