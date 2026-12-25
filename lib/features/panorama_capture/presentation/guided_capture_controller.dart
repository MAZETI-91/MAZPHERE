import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/errors/app_failure.dart';
import '../../../core/models/camera_calibration.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/models/capture_profile.dart';
import '../../camera/domain/camera_repository.dart';
import '../../gallery/domain/storage_repository.dart';
import '../data/orientation_sensor_service.dart';
import '../data/progressive_sphere_renderer.dart';
import '../domain/guided_capture_plan.dart';

/// Orchestrates adaptive profile-driven guided capture, real hardware FOV calibration,
/// progressive dark-to-lit spherical preview rendering, motion-stability gating,
/// pause/resume, duplicate prevention, undo/retake, and live capture warnings.
class GuidedCaptureController extends ChangeNotifier {
  GuidedCaptureController({
    required CameraPermissionGateway permissionGateway,
    required CameraGateway cameraGateway,
    required OrientationSensorGateway orientationGateway,
    required StorageRepository storageRepository,
    CaptureMode initialMode = CaptureMode.horizontalRing360,
    CaptureEnvironmentProfile initialProfile =
        CaptureEnvironmentProfile.smallIndoor,
    ProgressiveSphereRenderer? sphereRenderer,
    bool decodePreviewToUiImage = true,
  })  : _permissionGateway = permissionGateway,
        _cameraGateway = cameraGateway,
        _orientationGateway = orientationGateway,
        _storageRepository = storageRepository,
        _profileConfig = CaptureProfileCatalog.forProfile(initialProfile),
        _sphereRenderer = sphereRenderer ?? ProgressiveSphereRenderer(),
        _decodePreviewToUiImage = decodePreviewToUiImage,
        _plan = GuidedCapturePlan.forMode(
          initialMode,
          profileConfig: CaptureProfileCatalog.forProfile(initialProfile),
          calibration: cameraGateway.calibration,
        );

  final CameraPermissionGateway _permissionGateway;
  final CameraGateway _cameraGateway;
  final OrientationSensorGateway _orientationGateway;
  final StorageRepository _storageRepository;
  final ProgressiveSphereRenderer _sphereRenderer;
  final bool _decodePreviewToUiImage;

  CaptureProfileConfig _profileConfig;
  GuidedCapturePlan _plan;
  CaptureSession? _session;
  CameraPermissionState _permissionState = CameraPermissionState.unknown;
  CameraHardwareState _hardwareState = CameraHardwareState.uninitialized;
  DeviceOrientationReading _orientation = DeviceOrientationReading.zero();
  AppFailure? _failure;

  int _activeTargetIndex = 0;
  bool _autoCaptureEnabled = false;
  bool _isPaused = false;
  bool _showFullSphereMap = false;
  bool _isProjectingPreview = false;
  DateTime? _alignedSteadySince;
  DateTime? _lastCaptureFinishedAt;
  String? _lastCaptureConfirmation;
  String? _liveCaptureWarning;
  int _revealGeneration = 0;

  StreamSubscription<DeviceOrientationReading>? _orientationSub;
  bool _disposed = false;

  static const Duration _duplicateCaptureCooldown = Duration(milliseconds: 350);

  GuidedCapturePlan get plan => _plan;
  CaptureMode get mode => _plan.mode;
  CaptureProfileConfig get profileConfig => _profileConfig;
  CaptureEnvironmentProfile get profile => _profileConfig.profile;
  CameraCalibrationInfo get calibration => _cameraGateway.calibration;
  CaptureSession? get session => _session;
  List<CapturedFrame> get capturedFrames => _session?.frames ?? const [];
  CameraPermissionState get permissionState => _permissionState;
  CameraHardwareState get hardwareState => _hardwareState;
  DeviceOrientationReading get orientation => _orientation;
  AppFailure? get failure => _failure;
  CameraGateway get cameraGateway => _cameraGateway;
  bool get isExposureLocked => _cameraGateway.isExposureLocked;
  bool get autoCaptureEnabled => _autoCaptureEnabled;
  bool get isPaused => _isPaused;
  bool get showFullSphereMap => _showFullSphereMap;
  bool get isProjectingPreview => _isProjectingPreview;
  ProgressiveSphereSnapshot get sphereSnapshot => _sphereRenderer.snapshot;
  String? get lastCaptureConfirmation => _lastCaptureConfirmation;
  String? get liveCaptureWarning => _liveCaptureWarning;
  int get revealGeneration => _revealGeneration;

  Set<String> get capturedTargetIds =>
      capturedFrames.map((f) => f.targetId).whereType<String>().toSet();

  CaptureTarget get activeTarget =>
      _plan.targets[_activeTargetIndex.clamp(0, _plan.targets.length - 1)];

  AlignmentGuidance get alignmentGuidance => GuidedCapturePlan.evaluateAlignment(
        target: activeTarget,
        currentYawDeg: _orientation.yawDeg,
        currentPitchDeg: _orientation.pitchDeg,
        currentRollDeg: _orientation.rollDeg,
        angularVelocityDegPerSec: _orientation.angularVelocityDegPerSec,
        maxStableVelocityDegPerSec:
            _profileConfig.maxStableAngularVelocityDegPerSec,
      );

  double get autoCaptureDwellProgress {
    if (!_autoCaptureEnabled || _isPaused || _alignedSteadySince == null) {
      return 0.0;
    }
    final elapsedMs =
        DateTime.now().difference(_alignedSteadySince!).inMilliseconds;
    return (elapsedMs / _profileConfig.autoCaptureDwellMs).clamp(0.0, 1.0);
  }

  double get completionProgress {
    if (_plan.totalTargets == 0) return 0;
    return (capturedTargetIds.length / _plan.totalTargets).clamp(0.0, 1.0);
  }

  bool get isPlanComplete => capturedTargetIds.length >= _plan.totalTargets;

  bool get canFinishAndStitch =>
      capturedFrames.length >= AppConstants.minSourceImagesForStitching &&
      _hardwareState != CameraHardwareState.capturing;

  String get coverageHonestyNote {
    final step = _plan.effectiveHorizontalStepDeg.toStringAsFixed(1);
    final overlap = (_plan.nominalHorizontalOverlapRatio * 100).round();
    if (_plan.mode.supportsFullSphereCoverage) {
      if (isPlanComplete) {
        return 'All ${_plan.totalTargets} multi-row targets captured (${_profileConfig.profile.label}, $step° step, ~$overlap% nominal overlap). Final 360°×180° validity is verified only after stitching.';
      }
      return '${_profileConfig.profile.label} multi-row sphere: ${_plan.totalTargets} dynamic targets ($step° step, ~$overlap% overlap).';
    }
    return '${_plan.mode.label} · ${_profileConfig.profile.label} ($step° step, ~$overlap% overlap) — horizontal band only; sky & ground caps remain uncovered.';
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

      // Recompute dynamic capture plan using the device's real Camera2 FOV (or documented fallback).
      _plan = GuidedCapturePlan.forMode(
        _plan.mode,
        profileConfig: _profileConfig,
        calibration: _cameraGateway.calibration,
      );

      _session ??= await _storageRepository.createSession(
        _plan.mode,
        profile: _profileConfig.profile,
      );

      // Ensure spherical preview starts completely dark.
      await _sphereRenderer.clear(decodeToUiImage: _decodePreviewToUiImage);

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

  Future<void> changeProfile(CaptureEnvironmentProfile newProfile) async {
    if (newProfile == _profileConfig.profile) return;
    await applyProfileConfig(CaptureProfileCatalog.forProfile(newProfile));
  }

  Future<void> applyProfileConfig(CaptureProfileConfig newConfig) async {
    _profileConfig = newConfig;
    _plan = GuidedCapturePlan.forMode(
      _plan.mode,
      profileConfig: _profileConfig,
      calibration: _cameraGateway.calibration,
    );
    _activeTargetIndex = 0;
    _alignedSteadySince = null;
    _liveCaptureWarning = null;
    _lastCaptureConfirmation = null;
    _orientationGateway.recenterYaw();

    if (_session != null && _session!.frames.isEmpty) {
      _session = await _storageRepository.updateSession(
        _session!.copyWith(profile: _profileConfig.profile),
      );
    } else {
      _session = await _storageRepository.createSession(
        _plan.mode,
        profile: _profileConfig.profile,
      );
      await _sphereRenderer.clear(decodeToUiImage: _decodePreviewToUiImage);
    }
    _safeNotify();
  }

  Future<void> changeMode(CaptureMode newMode) async {
    if (newMode == _plan.mode) return;
    _plan = GuidedCapturePlan.forMode(
      newMode,
      profileConfig: _profileConfig,
      calibration: _cameraGateway.calibration,
    );
    _activeTargetIndex = 0;
    _alignedSteadySince = null;
    _liveCaptureWarning = null;
    _lastCaptureConfirmation = null;
    _orientationGateway.recenterYaw();

    if (_session != null && _session!.frames.isEmpty) {
      _session = await _storageRepository.updateSession(
        _session!.copyWith(mode: newMode, profile: _profileConfig.profile),
      );
    } else {
      _session = await _storageRepository.createSession(
        newMode,
        profile: _profileConfig.profile,
      );
      await _sphereRenderer.clear(decodeToUiImage: _decodePreviewToUiImage);
    }
    _safeNotify();
  }

  void setAutoCaptureEnabled(bool enabled) {
    _autoCaptureEnabled = enabled;
    _alignedSteadySince = null;
    _safeNotify();
  }

  void togglePaused() {
    _isPaused = !_isPaused;
    _alignedSteadySince = null;
    _safeNotify();
  }

  void toggleFullSphereMap() {
    _showFullSphereMap = !_showFullSphereMap;
    _safeNotify();
  }

  void recenterOrientation() {
    _orientationGateway.recenterYaw();
    _safeNotify();
  }

  void selectTarget(int index) {
    _activeTargetIndex = index.clamp(0, _plan.targets.length - 1);
    _alignedSteadySince = null;
    _safeNotify();
  }

  Future<void> toggleExposureLock() async {
    await _cameraGateway.setExposureAndFocusLock(
      !_cameraGateway.isExposureLocked,
    );
    _safeNotify();
  }

  Future<CapturedFrame?> captureCurrentTarget({bool isAutoTriggered = false}) async {
    if (_hardwareState != CameraHardwareState.ready ||
        _session == null ||
        _isPaused) {
      return null;
    }

    // Duplicate-capture protection cooldown.
    if (_lastCaptureFinishedAt != null &&
        DateTime.now().difference(_lastCaptureFinishedAt!) <
            _duplicateCaptureCooldown) {
      return null;
    }

    final target = activeTarget;
    if (isAutoTriggered && capturedTargetIds.contains(target.id)) {
      return null;
    }

    _failure = null;
    _hardwareState = CameraHardwareState.capturing;
    _alignedSteadySince = null;
    _safeNotify();

    try {
      final isFirstShot = _session!.frames.isEmpty;

      // If recapturing an already-captured target, cleanly remove previous frame first.
      final existing =
          _session!.frames.where((f) => f.targetId == target.id).toList();
      for (final oldFrame in existing) {
        _session = await _storageRepository.deleteSourceFrame(
          sessionId: _session!.id,
          frameId: oldFrame.id,
        );
        await _sphereRenderer.removeFrame(
          oldFrame.id,
          decodeToUiImage: _decodePreviewToUiImage,
        );
      }

      final result = await _cameraGateway.capturePhoto();
      final reading = _orientation;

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
        cameraOrientation: result.cameraOrientation,
        fovSource: result.fovSource,
        exposureLocked: result.exposureLocked,
        meanLuminance: result.meanLuminance,
        exposureInfo: result.exposureInfo,
        angularVelocityDegPerSec: reading.angularVelocityDegPerSec,
      );

      // Profile-aware exposure lock policy (avoid dark-corner lock in small indoor rooms).
      if (isFirstShot &&
          _profileConfig.autoLockExposureOnFirstShot &&
          !_cameraGateway.isExposureLocked) {
        await _cameraGateway.setExposureAndFocusLock(true);
      }

      _session = await _storageRepository.getSession(_session!.id);
      _lastCaptureFinishedAt = DateTime.now();
      _evaluateLiveCaptureWarnings(result, reading);
      _lastCaptureConfirmation =
          'Captured #${target.index + 1}/${_plan.totalTargets} (${target.row.label})';

      _advanceToNextUncapturedTarget();
      _hardwareState = CameraHardwareState.ready;
      _safeNotify();

      // Project captured photo onto progressive spherical preview off the UI thread.
      _isProjectingPreview = true;
      _safeNotify();
      await _sphereRenderer.addFrame(
        saved,
        decodeToUiImage: _decodePreviewToUiImage,
      );
      _isProjectingPreview = false;
      _revealGeneration++;
      _safeNotify();

      return saved;
    } on AppFailure catch (f) {
      _failure = f;
      _hardwareState = CameraHardwareState.ready;
      _isProjectingPreview = false;
      _safeNotify();
      return null;
    } catch (e) {
      _failure = CameraFailure(
        code: 'TARGET_CAPTURE_FAILED',
        message: 'Failed to capture target frame.',
        technicalDetails: e.toString(),
      );
      _hardwareState = CameraHardwareState.ready;
      _isProjectingPreview = false;
      _safeNotify();
      return null;
    }
  }

  /// Evaluates objective pre-stitch quality warnings (texture, luminance, motion).
  /// Never claims visual overlap purely from IMU orientation readings.
  void _evaluateLiveCaptureWarnings(
    CameraCaptureResult capture,
    DeviceOrientationReading reading,
  ) {
    if (reading.angularVelocityDegPerSec >
        _profileConfig.maxStableAngularVelocityDegPerSec * 1.4) {
      _liveCaptureWarning =
          'Phone moved during shot (${reading.angularVelocityDegPerSec.round()}°/s) — consider Undo & Retake while holding steady.';
      return;
    }
    if (capture.textureScore != null && capture.textureScore! < 0.16) {
      _liveCaptureWarning =
          'Low visual texture detected (smooth wall/surface) — stitching may struggle here; ensure room edges or furniture stay in frame.';
      return;
    }
    if (capture.meanLuminance != null && capture.meanLuminance! < 30.0) {
      _liveCaptureWarning =
          'Captured frame is very dark (luma ${capture.meanLuminance!.round()}/255) — unlock exposure or increase lighting.';
      return;
    }
    if (capture.meanLuminance != null && capture.meanLuminance! > 235.0) {
      _liveCaptureWarning =
          'Captured frame is heavily overexposed — bright highlights reduce matching keypoints.';
      return;
    }
    _liveCaptureWarning = null;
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
    _lastCaptureConfirmation =
        'Removed shot #${frame.sequenceIndex} — ready to retake';
    _alignedSteadySince = null;
    _safeNotify();

    // Revert the undone/retaken spherical patch cleanly back to dark.
    _isProjectingPreview = true;
    _safeNotify();
    await _sphereRenderer.removeFrame(
      frameId,
      decodeToUiImage: _decodePreviewToUiImage,
    );
    _isProjectingPreview = false;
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
        !_isPaused &&
        _hardwareState == CameraHardwareState.ready &&
        !capturedTargetIds.contains(activeTarget.id)) {
      final guidance = alignmentGuidance;
      if (guidance.isReadyForAutoCapture) {
        _alignedSteadySince ??= DateTime.now();
        final heldMs =
            DateTime.now().difference(_alignedSteadySince!).inMilliseconds;
        if (heldMs >= _profileConfig.autoCaptureDwellMs) {
          _alignedSteadySince = null;
          unawaited(captureCurrentTarget(isAutoTriggered: true));
        }
      } else {
        // Reset dwell immediately if user moves or shakes significantly.
        _alignedSteadySince = null;
      }
    } else {
      _alignedSteadySince = null;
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
    _sphereRenderer.dispose();
    _cameraGateway.dispose();
    super.dispose();
  }
}
