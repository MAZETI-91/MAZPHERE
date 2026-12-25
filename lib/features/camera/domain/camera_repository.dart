import 'dart:io';

import 'package:camera/camera.dart';

import '../../../core/models/camera_calibration.dart';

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

/// Captures raw file output, EXIF-upright dimensions, optical FOV, and exposure/texture telemetry.
class CameraCaptureResult {
  const CameraCaptureResult({
    required this.tempFile,
    required this.width,
    required this.height,
    required this.capturedAt,
    required this.estimatedHorizontalFovDeg,
    required this.estimatedVerticalFovDeg,
    this.cameraOrientation = 'portrait',
    this.fovSource = 'documented_fallback_54x68',
    this.exposureLocked = false,
    this.meanLuminance,
    this.textureScore,
    this.exposureInfo = const <String, dynamic>{},
  });

  final File tempFile;
  final int width;
  final int height;
  final DateTime capturedAt;
  final double estimatedHorizontalFovDeg;
  final double estimatedVerticalFovDeg;
  final String cameraOrientation;
  final String fovSource;
  final bool exposureLocked;
  final double? meanLuminance;

  /// Normalized visual edge-texture richness score in [0, 1] (values < 0.15 warn of low texture).
  final double? textureScore;
  final Map<String, dynamic> exposureInfo;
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
  CameraCalibrationInfo get calibration;

  Future<void> initialize({
    ResolutionPreset preset = ResolutionPreset.high,
    bool preferBackCamera = true,
  });

  Future<CameraCaptureResult> capturePhoto();

  Future<void> setExposureAndFocusLock(bool locked);

  Future<void> dispose();
}
