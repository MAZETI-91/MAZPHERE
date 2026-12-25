import '../constants/app_constants.dart';

/// Camera optical FOV calibration obtained from native device hardware
/// characteristics (Android Camera2) or a clearly documented fallback estimate.
class CameraCalibrationInfo {
  const CameraCalibrationInfo({
    required this.portraitHorizontalFovDeg,
    required this.portraitVerticalFovDeg,
    required this.isHardwareCalibrated,
    required this.source,
    this.focalLengthMm,
    this.sensorWidthMm,
    this.sensorHeightMm,
    this.sensorOrientationDeg,
    this.cameraId,
  });

  final double portraitHorizontalFovDeg;
  final double portraitVerticalFovDeg;
  final bool isHardwareCalibrated;
  final String source;
  final double? focalLengthMm;
  final double? sensorWidthMm;
  final double? sensorHeightMm;
  final int? sensorOrientationDeg;
  final String? cameraId;

  factory CameraCalibrationInfo.fallback() => const CameraCalibrationInfo(
        portraitHorizontalFovDeg: AppConstants.defaultHorizontalFovDeg,
        portraitVerticalFovDeg: AppConstants.defaultVerticalFovDeg,
        isHardwareCalibrated: false,
        source: 'documented_fallback_54x68',
      );

  double horizontalFovFor({required bool isLandscape}) =>
      isLandscape ? portraitVerticalFovDeg : portraitHorizontalFovDeg;

  double verticalFovFor({required bool isLandscape}) =>
      isLandscape ? portraitHorizontalFovDeg : portraitVerticalFovDeg;

  String get summaryLabel => isHardwareCalibrated
      ? '${portraitHorizontalFovDeg.toStringAsFixed(1)}°×${portraitVerticalFovDeg.toStringAsFixed(1)}° (Hardware FOV)'
      : '${portraitHorizontalFovDeg.toStringAsFixed(0)}°×${portraitVerticalFovDeg.toStringAsFixed(0)}° (Fallback FOV)';

  Map<String, dynamic> toJson() => {
        'portraitHorizontalFovDeg': portraitHorizontalFovDeg,
        'portraitVerticalFovDeg': portraitVerticalFovDeg,
        'isHardwareCalibrated': isHardwareCalibrated,
        'source': source,
        'focalLengthMm': focalLengthMm,
        'sensorWidthMm': sensorWidthMm,
        'sensorHeightMm': sensorHeightMm,
        'sensorOrientationDeg': sensorOrientationDeg,
        'cameraId': cameraId,
      };
}
