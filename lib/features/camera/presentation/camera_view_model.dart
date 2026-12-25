import 'package:flutter/foundation.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/models/capture_models.dart';
import '../../gallery/domain/storage_repository.dart';
import '../domain/camera_repository.dart';

/// Controller for the standalone Camera Screen (test capture, frame review,
/// delete & recapture, exposure lock, and permission/error handling).
class CameraViewModel extends ChangeNotifier {
  CameraViewModel({
    required CameraPermissionGateway permissionGateway,
    required CameraGateway cameraGateway,
    required StorageRepository storageRepository,
  })  : _permissionGateway = permissionGateway,
        _cameraGateway = cameraGateway,
        _storageRepository = storageRepository;

  final CameraPermissionGateway _permissionGateway;
  final CameraGateway _cameraGateway;
  final StorageRepository _storageRepository;

  CameraPermissionState _permissionState = CameraPermissionState.unknown;
  CameraHardwareState _hardwareState = CameraHardwareState.uninitialized;
  AppFailure? _failure;
  CaptureSession? _session;
  bool _disposed = false;

  CameraPermissionState get permissionState => _permissionState;
  CameraHardwareState get hardwareState => _hardwareState;
  AppFailure? get failure => _failure;
  CaptureSession? get session => _session;
  List<CapturedFrame> get capturedFrames => _session?.frames ?? const [];
  CameraGateway get cameraGateway => _cameraGateway;
  bool get isExposureLocked => _cameraGateway.isExposureLocked;

  Future<void> initialize() async {
    _failure = null;
    _hardwareState = CameraHardwareState.initializing;
    _safeNotify();

    try {
      await _storageRepository.initialize();
      var perm = await _permissionGateway.checkCameraPermission();
      if (perm != CameraPermissionState.granted) {
        perm = await _permissionGateway.requestCameraPermission();
      }
      _permissionState = perm;

      if (perm != CameraPermissionState.granted) {
        _hardwareState = CameraHardwareState.permissionDenied;
        _failure = PermissionFailure(
          code: perm == CameraPermissionState.permanentlyDenied
              ? 'CAMERA_PERMISSION_PERMANENTLY_DENIED'
              : 'CAMERA_PERMISSION_DENIED',
          message: perm == CameraPermissionState.permanentlyDenied
              ? 'Camera permission is permanently denied. Enable it in system settings to capture photographs.'
              : 'Camera permission is required to display live preview and capture photographs.',
          isPermanentlyDenied: perm == CameraPermissionState.permanentlyDenied,
        );
        _safeNotify();
        return;
      }

      await _cameraGateway.initialize();
      _session ??= await _storageRepository.createSession(
        CaptureMode.wideArc180,
      );
      _hardwareState = CameraHardwareState.ready;
      _safeNotify();
    } on AppFailure catch (f) {
      _failure = f;
      _hardwareState = CameraHardwareState.error;
      _safeNotify();
    } catch (e) {
      _failure = CameraFailure(
        code: 'CAMERA_INIT_UNEXPECTED',
        message: 'Could not initialize camera preview.',
        technicalDetails: e.toString(),
      );
      _hardwareState = CameraHardwareState.error;
      _safeNotify();
    }
  }

  Future<CapturedFrame?> captureSingleFrame() async {
    if (_hardwareState != CameraHardwareState.ready || _session == null) {
      return null;
    }

    _failure = null;
    _hardwareState = CameraHardwareState.capturing;
    _safeNotify();

    try {
      final result = await _cameraGateway.capturePhoto();
      final nextIndex = _session!.frames.length + 1;
      final saved = await _storageRepository.saveSourceFrame(
        sessionId: _session!.id,
        temporaryCaptureFile: result.tempFile,
        sequenceIndex: nextIndex,
        yawDeg: 0,
        pitchDeg: 0,
        rollDeg: 0,
        width: result.width,
        height: result.height,
        horizontalFovDeg: result.estimatedHorizontalFovDeg,
        verticalFovDeg: result.estimatedVerticalFovDeg,
        cameraOrientation: result.cameraOrientation,
        fovSource: result.fovSource,
        exposureLocked: result.exposureLocked,
        meanLuminance: result.meanLuminance,
        exposureInfo: result.exposureInfo,
      );
      _session = await _storageRepository.getSession(_session!.id);
      _hardwareState = CameraHardwareState.ready;
      _safeNotify();
      return saved;
    } on AppFailure catch (f) {
      _failure = f;
      _hardwareState = CameraHardwareState.ready;
      _safeNotify();
      return null;
    } catch (e) {
      _failure = CameraFailure(
        code: 'CAPTURE_FAILED',
        message: 'Failed to capture photograph.',
        technicalDetails: e.toString(),
      );
      _hardwareState = CameraHardwareState.ready;
      _safeNotify();
      return null;
    }
  }

  Future<void> deleteFrame(String frameId) async {
    if (_session == null) return;
    try {
      _session = await _storageRepository.deleteSourceFrame(
        sessionId: _session!.id,
        frameId: frameId,
      );
      _safeNotify();
    } on AppFailure catch (f) {
      _failure = f;
      _safeNotify();
    }
  }

  Future<CapturedFrame?> recaptureFrame(String frameId) async {
    await deleteFrame(frameId);
    return captureSingleFrame();
  }

  Future<void> toggleExposureLock() async {
    await _cameraGateway.setExposureAndFocusLock(!_cameraGateway.isExposureLocked);
    _safeNotify();
  }

  Future<bool> openSettings() => _permissionGateway.openSystemAppSettings();

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cameraGateway.dispose();
    super.dispose();
  }
}
