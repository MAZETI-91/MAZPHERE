import 'package:permission_handler/permission_handler.dart';

import '../domain/camera_repository.dart';

/// Runtime camera permission service backed by `permission_handler`.
class PermissionService implements CameraPermissionGateway {
  @override
  Future<CameraPermissionState> checkCameraPermission() async {
    final status = await Permission.camera.status;
    return _mapStatus(status);
  }

  @override
  Future<CameraPermissionState> requestCameraPermission() async {
    final status = await Permission.camera.request();
    return _mapStatus(status);
  }

  @override
  Future<bool> openSystemAppSettings() {
    return openAppSettings();
  }

  CameraPermissionState _mapStatus(PermissionStatus status) {
    if (status.isGranted || status.isLimited) {
      return CameraPermissionState.granted;
    }
    if (status.isPermanentlyDenied) {
      return CameraPermissionState.permanentlyDenied;
    }
    if (status.isRestricted) {
      return CameraPermissionState.restricted;
    }
    return CameraPermissionState.denied;
  }
}
