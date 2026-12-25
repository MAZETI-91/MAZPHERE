import 'dart:io';

import 'package:flutter/services.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/models/camera_calibration.dart';

/// Queries real device optical FOV characteristics when available.
abstract class CameraCalibrationGateway {
  Future<CameraCalibrationInfo> loadCalibration({bool preferBackCamera = true});
}

/// Android Camera2 implementation backed by [CameraCalibrationHelper.kt].
class PlatformCameraCalibrationService implements CameraCalibrationGateway {
  PlatformCameraCalibrationService({MethodChannel? methodChannel})
      : _methodChannel = methodChannel ??
            const MethodChannel(AppConstants.stitcherMethodChannel);

  final MethodChannel _methodChannel;

  @override
  Future<CameraCalibrationInfo> loadCalibration({
    bool preferBackCamera = true,
  }) async {
    if (!Platform.isAndroid) {
      return CameraCalibrationInfo.fallback();
    }
    try {
      final map = await _methodChannel.invokeMapMethod<String, dynamic>(
        'getCameraCharacteristics',
        <String, dynamic>{'preferBackCamera': preferBackCamera},
      );
      if (map == null) return CameraCalibrationInfo.fallback();

      final isCalibrated = map['isHardwareCalibrated'] as bool? ?? false;
      final hFov = (map['portraitHorizontalFovDeg'] as num?)?.toDouble();
      final vFov = (map['portraitVerticalFovDeg'] as num?)?.toDouble();
      if (hFov == null || vFov == null || hFov <= 15 || vFov <= 15) {
        return CameraCalibrationInfo.fallback();
      }
      return CameraCalibrationInfo(
        portraitHorizontalFovDeg: hFov,
        portraitVerticalFovDeg: vFov,
        isHardwareCalibrated: isCalibrated,
        source: map['source']?.toString() ?? 'android_camera2_characteristics',
        focalLengthMm: (map['focalLengthMm'] as num?)?.toDouble(),
        sensorWidthMm: (map['sensorWidthMm'] as num?)?.toDouble(),
        sensorHeightMm: (map['sensorHeightMm'] as num?)?.toDouble(),
        sensorOrientationDeg: (map['sensorOrientationDeg'] as num?)?.toInt(),
        cameraId: map['cameraId']?.toString(),
      );
    } on MissingPluginException {
      return CameraCalibrationInfo.fallback();
    } on PlatformException {
      return CameraCalibrationInfo.fallback();
    }
  }
}
