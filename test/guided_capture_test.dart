import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mazphere/core/models/capture_models.dart';
import 'package:mazphere/core/utils/orientation_math.dart';
import 'package:mazphere/features/camera/domain/camera_repository.dart';
import 'package:mazphere/features/gallery/data/local_storage_service.dart';
import 'package:mazphere/features/panorama_capture/data/orientation_sensor_service.dart';
import 'package:mazphere/features/panorama_capture/domain/guided_capture_plan.dart';
import 'package:mazphere/features/panorama_capture/presentation/guided_capture_controller.dart';
import 'package:path/path.dart' as p;

class _GrantedPermission implements CameraPermissionGateway {
  @override
  Future<CameraPermissionState> checkCameraPermission() async =>
      CameraPermissionState.granted;

  @override
  Future<CameraPermissionState> requestCameraPermission() async =>
      CameraPermissionState.granted;

  @override
  Future<bool> openSystemAppSettings() async => true;
}

class _StubCamera implements CameraGateway {
  _StubCamera(this.dir);
  final Directory dir;
  bool _init = false;
  bool _locked = false;
  int _seq = 0;

  @override
  bool get isInitialized => _init;
  @override
  CameraController? get controller => null;
  @override
  bool get isExposureLocked => _locked;
  @override
  double get previewAspectRatio => 3 / 4;

  @override
  Future<void> initialize({
    ResolutionPreset preset = ResolutionPreset.high,
    bool preferBackCamera = true,
  }) async {
    _init = true;
  }

  @override
  Future<CameraCaptureResult> capturePhoto() async {
    _seq++;
    final im = img.Image(width: 200, height: 150);
    img.fill(im, color: img.ColorRgb8(40, 120, 200));
    final f = File(p.join(dir.path, 'guided_$_seq.jpg'));
    await f.writeAsBytes(img.encodeJpg(im, quality: 90));
    return CameraCaptureResult(
      tempFile: f,
      width: 200,
      height: 150,
      capturedAt: DateTime.now().toUtc(),
      estimatedHorizontalFovDeg: 54.0,
      estimatedVerticalFovDeg: 68.0,
    );
  }

  @override
  Future<void> setExposureAndFocusLock(bool locked) async => _locked = locked;

  @override
  Future<void> dispose() async => _init = false;
}

class _FakeOrientationSensor implements OrientationSensorGateway {
  final _ctrl = StreamController<DeviceOrientationReading>.broadcast();
  DeviceOrientationReading _latest = DeviceOrientationReading(
    yawDeg: 0,
    pitchDeg: 0,
    rollDeg: 0,
    timestamp: DateTime.now(),
    isSensorLive: true,
  );

  @override
  Stream<DeviceOrientationReading> get orientationStream => _ctrl.stream;

  @override
  DeviceOrientationReading get latestReading => _latest;

  void emit({required double yaw, required double pitch, double roll = 0}) {
    _latest = DeviceOrientationReading(
      yawDeg: OrientationMath.normalizeYawDeg(yaw),
      pitchDeg: OrientationMath.clampPitchDeg(pitch),
      rollDeg: roll,
      timestamp: DateTime.now(),
      isSensorLive: true,
    );
    _ctrl.add(_latest);
  }

  @override
  Future<void> start() async {}

  @override
  void recenterYaw() => emit(yaw: 0, pitch: _latest.pitchDeg, roll: _latest.rollDeg);

  @override
  Future<void> stop() async => _ctrl.close();
}

void main() {
  test('Capture modes honestly declare spherical coverage support and target plans', () {
    final arc = GuidedCapturePlan.forMode(CaptureMode.wideArc180);
    final ring = GuidedCapturePlan.forMode(CaptureMode.horizontalRing360);
    final sphere = GuidedCapturePlan.forMode(CaptureMode.multiRowSphere);

    expect(arc.totalTargets, 6);
    expect(arc.mode.supportsFullSphereCoverage, isFalse);

    expect(ring.totalTargets, 12);
    expect(ring.mode.supportsFullSphereCoverage, isFalse);
    expect(ring.nominalHorizontalOverlapRatio, greaterThan(0.35));

    expect(sphere.totalTargets, 26);
    expect(sphere.mode.supportsFullSphereCoverage, isTrue);
    expect(
      sphere.targets.map((t) => t.row).toSet(),
      containsAll([
        CaptureRow.equator,
        CaptureRow.upper,
        CaptureRow.lower,
        CaptureRow.zenith,
        CaptureRow.nadir,
      ]),
    );
  });

  test('Alignment math handles 360° wraparound discontinuity and zenith poles accurately', () {
    const target = CaptureTarget(
      id: 'eq_1',
      index: 0,
      row: CaptureRow.equator,
      targetYawDeg: 2.0,
      targetPitchDeg: 0.0,
      toleranceDeg: 9.0,
    );

    final g = GuidedCapturePlan.evaluateAlignment(
      target: target,
      currentYawDeg: 358.0,
      currentPitchDeg: 1.0,
      currentRollDeg: 0.5,
    );
    expect(g.deltaYawDeg, closeTo(4.0, 0.01));
    expect(g.angularDistanceDeg, lessThan(5.0));
    expect(g.isAligned, isTrue);

    // At zenith (+85°), yaw matters far less due to spherical cosine foreshortening.
    const zenithTarget = CaptureTarget(
      id: 'zenith_1',
      index: 24,
      row: CaptureRow.zenith,
      targetYawDeg: 0.0,
      targetPitchDeg: 85.0,
      toleranceDeg: 14.0,
    );
    final gZenith = GuidedCapturePlan.evaluateAlignment(
      target: zenithTarget,
      currentYawDeg: 180.0,
      currentPitchDeg: 86.0,
      currentRollDeg: 35.0, // Roll ignored at poles
    );
    expect(gZenith.angularDistanceDeg, lessThan(10.0));
    expect(gZenith.isAligned, isTrue);
  });

  test('GuidedCaptureController tracks progress, delete/recapture, and finalization', () async {
    final tmp = await Directory.systemTemp.createTemp('mazphere_guided_');
    addTearDown(() => tmp.delete(recursive: true));

    final storage = LocalStorageService(rootOverride: tmp);
    final sensor = _FakeOrientationSensor();
    final ctrl = GuidedCaptureController(
      permissionGateway: _GrantedPermission(),
      cameraGateway: _StubCamera(tmp),
      orientationGateway: sensor,
      storageRepository: storage,
      initialMode: CaptureMode.wideArc180,
    );

    await ctrl.initialize();
    expect(ctrl.activeTarget.id, 'eq_1');
    expect(ctrl.canFinishAndStitch, isFalse);

    final f1 = await ctrl.captureCurrentTarget();
    expect(f1, isNotNull);
    expect(ctrl.activeTarget.id, 'eq_2');
    expect(ctrl.isExposureLocked, isTrue); // Auto-locks AE/AF after first frame

    final f2 = await ctrl.captureCurrentTarget();
    expect(f2, isNotNull);
    expect(ctrl.capturedFrames.length, 2);
    expect(ctrl.canFinishAndStitch, isTrue);

    // Delete first frame -> HUD immediately selects eq_1 for recapture.
    await ctrl.deleteFrameAndPrepareRecapture(f1!.id);
    expect(ctrl.capturedFrames.length, 1);
    expect(ctrl.activeTarget.id, 'eq_1');

    // Recapture eq_1 and finalize session.
    await ctrl.captureCurrentTarget();
    expect(ctrl.capturedFrames.length, 2);

    final readySession = await ctrl.finalizeSessionForStitching();
    expect(readySession, isNotNull);
    expect(readySession!.status, SessionStatus.readyForProcessing);

    ctrl.dispose();
  });
}
