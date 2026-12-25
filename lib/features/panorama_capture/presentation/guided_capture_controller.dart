import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/errors/app_failure.dart';
import '../../../core/models/capture_models.dart';
import '../../camera/domain/camera_repository.dart';
import '../../gallery/domain/storage_repository.dart';
import '../data/orientation_sensor_service.dart';
import '../domain/guided_capture_plan.dart';

/// Orchestrates guided 360° / multi-row panorama capture:
/// camera lifecycle, sensor-driven HUD guidance, target tracking,
/// frame deletion/recapture, and session persistence.
class GuidedCaptureController extends ChangeNotifier {
  GuidedCaptureController({
    required CameraPermissionGateway permissionGateway,
    required CameraGateway cameraGateway,
    required OrientationSensorGateway orientationGateway,
    required StorageRepository storageRepository,
    CaptureMode initialMode = CaptureMode.horizontalRing360,
  })  : _permissionGateway = permissionGateway,
        _cameraGateway = cameraGateway,
        _orientationGateway = orientationGateway,
        _storageRepository = storageRepository,
        _plan = GuidedCapturePlan.forMode(initialMode);

  final CameraPermissionGateway _permissionGateway;
  final CameraGateway _cameraGateway;
  final OrientationSensorGateway _orientationGateway;
  final StorageRepository _storageRepository;

  GuidedCapturePlan _plan;
  CaptureSession? _session;
  CameraPermissionState _permissionState = CameraPermissionState.unknown;
  CameraHardwareState _hardwareState = CameraHardwareState.uninitialized;
  DeviceOrientationReading _orientation = DeviceOrientationReading.zero();
  AppFailure? _failure;

  int _activeTargetIndex = 0;
  bool _autoCaptureEnabled = false;
  DateTime? _alignedSince;
  StreamSubscription<DeviceOrientationReading>? _orientationSub;
  bool _disposed = false;

  GuidedCapturePlan get plan => _plan;
  CaptureMode get mode => _plan.mode;
  CaptureSession? get session => _session;
  List<CapturedFrame> get capturedFrames => _session?.frames ?? const [];
  CameraPermissionState get permissionState => _permissionState;
  CameraHardwareState get hardwareState => _hardwareState;
  DeviceOrientationReading get orientation => _orientation;
  AppFailure? get failure => _failure;
  CameraGateway get cameraGateway => _cameraGateway;
  bool get isExposureLocked => _cameraGateway.isExposureLocked;
  bool get autoCaptureEnabled => _autoCaptureEnabled;

  Set<String> get capturedTargetIds =>
      capturedFrames.map((f) => f.targetId).whereType<String>().toSet();

  CaptureTarget get activeTarget =>
      _plan.targets[_activeTargetIndex.clamp(0, _plan.targets.length - 1)];

  AlignmentGuidance get alignmentGuidance => GuidedCapturePlan.evaluateAlignment(
        target: activeTarget,
        currentYawDeg: _orientation.yawDeg,
        currentPitchDeg: _orientation.pitchDeg,
        currentRollDeg: _orientation.rollDeg,
      );

  double get completionProgress {
    if (_plan.totalTargets == 0) return 0;
    return (capturedTargetIds.length / _plan.totalTargets).clamp(0.0, 1.0);
  }

  bool get isPlanComplete => capturedTargetIds.length >= _plan.totalTargets;

  bool get canFinishAndStitch =>
      capturedFrames.length >= AppConstants.minSourceImagesForStitching &&
      _hardwareState != CameraHardwareState.capturing;

  String get coverageHonestyNote {
    if (_plan.mode.supportsFullSphereCoverage) {
      if (isPlanComplete) {
        return 'All multi-row targets captured (equator, upper, lower, zenith, nadir). Full-sphere validity will still be verified after stitching.';
      }
      return 'Multi-row sphere plan active: capture all 26 targets across horizon, upper, lower, zenith, and nadir rows for full spherical coverage.';
    }
    return '${_plan.mode.label} covers horizontal rotation only — sky zenith and ground nadir caps will remain uncovered (partial spherical output).';
  }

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
              ? 'Camera permission is permanently denied. Enable it in Settings to begin guided capture.'
              : 'Camera permission is needed for guided 360° capture.',
          isPermanentlyDenied: perm == CameraPermissionState.permanentlyDenied,
        );
        _safeNotify();
        return;
      }

      await _cameraGateway.initialize();
      _session ??= await _storageRepository.createSession(_plan.mode);

      await _orientationGateway.start();
      _orientationGateway.recenterYaw();
      _orientation = _orientationGateway.latestReading;
      _orientationSub?.cancel();
      _orientationSub = _orientationGateway.orientationStream.listen(
        _onOrientationUpdated,
      );

      _hardwareState = CameraHardwareState.ready;
      _safeNotify();
    } on AppFailure catch (f) {
      _failure = f;
      _hardwareState = CameraHardwareState.error;
      _safeNotify();
    } catch (e) {
      _failure = CameraFailure(
        code: 'GUIDED_CAPTURE_INIT_ERROR',
        message: 'Failed to start guided panorama capture.',
        technicalDetails: e.toString(),
      );
      _hardwareState = CameraHardwareState.error;
      _safeNotify();
    }
  }

  Future<void> changeMode(CaptureMode newMode) async {
    if (newMode == _plan.mode) return;
    _plan = GuidedCapturePlan.forMode(newMode);
    _activeTargetIndex = 0;
    _alignedSince = null;
    _orientationGateway.recenterYaw();

    // Start a fresh session if current session has frames from a different mode,
    // or update mode in place if empty.
    if (_session != null && _session!.frames.isEmpty) {
      _session = await _storageRepository.updateSession(
        _session!.copyWith(mode: newMode),
      );
    } else {
      _session = await _storageRepository.createSession(newMode);
    }
    _safeNotify();
  }

  void setAutoCaptureEnabled(bool enabled) {
    _autoCaptureEnabled = enabled;
    _alignedSince = null;
    _safeNotify();
  }

  void recenterOrientation() {
    _orientationGateway.recenterYaw();
    _safeNotify();
  }

  void selectTarget(int index) {
    _activeTargetIndex = index.clamp(0, _plan.targets.length - 1);
    _alignedSince = null;
    _safeNotify();
  }

  Future<void> toggleExposureLock() async {
    await _cameraGateway.setExposureAndFocusLock(
      !_cameraGateway.isExposureLocked,
    );
    _safeNotify();
  }

  Future<CapturedFrame?> captureCurrentTarget() async {
    if (_hardwareState != CameraHardwareState.ready || _session == null) {
      return null;
    }

    _failure = null;
    _hardwareState = CameraHardwareState.capturing;
    _alignedSince = null;
    _safeNotify();

    try {
      // Lock AE/AF automatically after first shot if user hasn't explicitly toggled,
      // helping prevent brightness drift across panoramic frames.
      final isFirstShot = _session!.frames.isEmpty;

      final target = activeTarget;
      // If recapturing an already-captured target, remove old frame cleanly first.
      final existing = _session!.frames
          .where((f) => f.targetId == target.id)
          .toList();
      for (final oldFrame in existing) {
        _session = await _storageRepository.deleteSourceFrame(
          sessionId: _session!.id,
          frameId: oldFrame.id,
        );
      }

      final result = await _cameraGateway.capturePhoto();
      final reading = _orientation;

      // Use live sensor pose when available, otherwise record target nominal pose.
      final recordedYaw =
          reading.isSensorLive ? reading.yawDeg : target.targetYawDeg;
      final recordedPitch =
          reading.isSensorLive ? reading.pitchDeg : target.targetPitchDeg;
      final recordedRoll = reading.isSensorLive ? reading.rollDeg : 0.0;

      final saved = await _storageRepository.saveSourceFrame(
        sessionId: _session!.id,
        temporaryCaptureFile: result.tempFile,
        sequenceIndex: target.index + 1,
        yawDeg: recordedYaw,
        pitchDeg: recordedPitch,
        rollDeg: recordedRoll,
        width: result.width,
        height: result.height,
        targetId: target.id,
        row: target.row,
        horizontalFovDeg: result.estimatedHorizontalFovDeg,
        verticalFovDeg: result.estimatedVerticalFovDeg,
      );

      if (isFirstShot && !_cameraGateway.isExposureLocked) {
        await _cameraGateway.setExposureAndFocusLock(true);
      }

      _session = await _storageRepository.getSession(_session!.id);
      _advanceToNextUncapturedTarget();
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
        code: 'TARGET_CAPTURE_FAILED',
        message: 'Failed to capture target frame.',
        technicalDetails: e.toString(),
      );
      _hardwareState = CameraHardwareState.ready;
      _safeNotify();
      return null;
    }
  }

  Future<void> deleteFrameAndPrepareRecapture(String frameId) async {
    if (_session == null) return;
    final frame = _session!.frames.where((f) => f.id == frameId).firstOrNull;
    if (frame == null) return;

    _session = await _storageRepository.deleteSourceFrame(
      sessionId: _session!.id,
      frameId: frameId,
    );

    if (frame.targetId != null) {
      final targetIdx = _plan.targets.indexWhere((t) => t.id == frame.targetId);
      if (targetIdx != -1) {
        _activeTargetIndex = targetIdx;
      }
    }
    _safeNotify();
  }

  Future<void> deleteLastFrame() async {
    if (_session == null || _session!.frames.isEmpty) return;
    final last = _session!.frames.last;
    await deleteFrameAndPrepareRecapture(last.id);
  }

  Future<CaptureSession?> finalizeSessionForStitching() async {
    if (_session == null || !canFinishAndStitch) return null;
    _session = await _storageRepository.updateSession(
      _session!.copyWith(
        status: SessionStatus.readyForProcessing,
        clearLastError: true,
      ),
    );
    _safeNotify();
    return _session;
  }

  Future<bool> openSettings() => _permissionGateway.openSystemAppSettings();

  void _advanceToNextUncapturedTarget() {
    final captured = capturedTargetIds;
    for (var offset = 1; offset <= _plan.targets.length; offset++) {
      final candidate = (_activeTargetIndex + offset) % _plan.targets.length;
      if (!captured.contains(_plan.targets[candidate].id)) {
        _activeTargetIndex = candidate;
        return;
      }
    }
  }

  void _onOrientationUpdated(DeviceOrientationReading reading) {
    _orientation = reading;
    if (_autoCaptureEnabled &&
        _hardwareState == CameraHardwareState.ready &&
        !capturedTargetIds.contains(activeTarget.id)) {
      final guidance = alignmentGuidance;
      if (guidance.isAligned) {
        _alignedSince ??= DateTime.now();
        final heldMs = DateTime.now().difference(_alignedSince!).inMilliseconds;
        if (heldMs >= 650) {
          _alignedSince = null;
          unawaited(captureCurrentTarget());
        }
      } else {
        _alignedSince = null;
      }
    } else {
      _alignedSince = null;
    }
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _orientationSub?.cancel();
    _orientationGateway.stop();
    _cameraGateway.dispose();
    super.dispose();
  }
}
