import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mazphere/core/models/camera_calibration.dart';
import 'package:mazphere/core/models/capture_models.dart';
import 'package:mazphere/core/models/capture_profile.dart';
import 'package:mazphere/core/models/panorama_models.dart';
import 'package:mazphere/features/camera/domain/camera_repository.dart';
import 'package:mazphere/features/gallery/data/local_storage_service.dart';
import 'package:mazphere/features/panorama_capture/data/orientation_sensor_service.dart';
import 'package:mazphere/features/panorama_capture/data/progressive_sphere_renderer.dart';
import 'package:mazphere/features/panorama_capture/domain/guided_capture_plan.dart';
import 'package:mazphere/features/panorama_capture/presentation/guided_capture_controller.dart';
import 'package:mazphere/features/panorama_processing/data/dart_spherical_stitching_engine.dart';
import 'package:mazphere/features/panorama_processing/data/stitching_coordinator.dart';
import 'package:mazphere/features/panorama_processing/domain/equirectangular_validator.dart';
import 'package:path/path.dart' as p;

/// Physically grounded 3D cylindrical-room renderer supporting:
/// - Variable room radius `wallRadiusM` (e.g. 1.25 m small bedroom vs 3.5 m large room vs 50 m outdoor)
/// - Realistic off-center handheld lens pivot radius `pivotOffsetM` (induces true 3D close-range parallax!)
/// - Low-texture wall contrast scaling
/// - Optional nearby foreground occluder object at `nearbyObjectDistM`
/// - Optional moving object shifting azimuth each frame
img.Image _render3dRoomFrame({
  required img.Image wallTexture,
  required double yawDeg,
  required double pitchDeg,
  required double wallRadiusM,
  required double pivotOffsetM,
  int width = 260,
  int height = 195,
  double horizontalFovDeg = 54.0,
  double? nearbyObjectYawDeg,
  double nearbyObjectDistM = 0.72,
  double? movingObjectYawDeg,
}) {
  final out = img.Image(width: width, height: height);
  final f = (width * 0.5) / math.tan((horizontalFovDeg * math.pi / 180.0) * 0.5);
  final cx = width * 0.5;
  final cy = height * 0.5;

  final yRad = yawDeg * math.pi / 180.0;
  final pRad = pitchDeg * math.pi / 180.0;
  final cyaw = math.cos(yRad);
  final syaw = math.sin(yRad);
  final cpitch = math.cos(pRad);
  final spitch = math.sin(pRad);

  // Camera optical center sits `pivotOffsetM` in front of the photographer's body axis.
  final camX = pivotOffsetM * syaw;
  final camZ = pivotOffsetM * cyaw;
  final tw = wallTexture.width;
  final th = wallTexture.height;

  // Optional nearby foreground pillar position (world XZ).
  final nearX = nearbyObjectYawDeg != null
      ? nearbyObjectDistM * math.sin(nearbyObjectYawDeg * math.pi / 180.0)
      : 0.0;
  final nearZ = nearbyObjectYawDeg != null
      ? nearbyObjectDistM * math.cos(nearbyObjectYawDeg * math.pi / 180.0)
      : 0.0;

  for (var v = 0; v < height; v++) {
    for (var u = 0; u < width; u++) {
      final lx = (u - cx) / f;
      final ly = (v - cy) / f;
      const lz = 1.0;
      final norm = math.sqrt(lx * lx + ly * ly + lz * lz);
      final rx = lx / norm;
      final ry = ly / norm;
      final rz = lz / norm;

      final px = rx;
      final py = cpitch * ry - spitch * rz;
      final pz = spitch * ry + cpitch * rz;

      final dx = cyaw * px + syaw * pz;
      final dy = py;
      final dz = -syaw * px + cyaw * pz;

      // Intersect ray (camX + t*dx, t*dy, camZ + t*dz) with vertical cylinder x^2 + z^2 = R^2.
      final a = dx * dx + dz * dz;
      final b = 2.0 * (camX * dx + camZ * dz);
      final c = camX * camX + camZ * camZ - wallRadiusM * wallRadiusM;
      final disc = b * b - 4.0 * a * c;
      final tWall = (a > 1e-8 && disc >= 0)
          ? (-b + math.sqrt(disc)) / (2.0 * a)
          : wallRadiusM;

      final hitX = camX + tWall * dx;
      final hitY = tWall * dy;
      final hitZ = camZ + tWall * dz;

      // Check optional nearby 3D cylindrical foreground object (radius 0.18 m).
      var hitNearby = false;
      if (nearbyObjectYawDeg != null) {
        final ox = camX - nearX;
        final oz = camZ - nearZ;
        final bo = 2.0 * (ox * dx + oz * dz);
        final co = ox * ox + oz * oz - 0.18 * 0.18;
        final dObj = bo * bo - 4.0 * a * co;
        if (dObj >= 0 && a > 1e-8) {
          final tObj = (-bo - math.sqrt(dObj)) / (2.0 * a);
          if (tObj > 0.1 && tObj < tWall && (tObj * dy).abs() < 0.6) {
            hitNearby = true;
            final stripe = (((tObj * dy) * 28).floor() + ((u ~/ 6))) & 1;
            out.setPixelRgb(
              u,
              v,
              stripe == 0 ? 235 : 40,
              stripe == 0 ? 95 : 195,
              stripe == 0 ? 35 : 220,
            );
          }
        }
      }
      if (hitNearby) continue;

      final worldTheta = math.atan2(hitX, hitZ);
      final worldPhi = math.atan2(hitY, wallRadiusM).clamp(-math.pi / 2 + 0.01, math.pi / 2 - 0.01);

      // Optional moving foreground marker shifting across frames
      if (movingObjectYawDeg != null) {
        final objRad = movingObjectYawDeg * math.pi / 180.0;
        var dAng = worldTheta - objRad;
        while (dAng > math.pi) {
          dAng -= 2 * math.pi;
        }
        while (dAng < -math.pi) {
          dAng += 2 * math.pi;
        }
        if (dAng.abs() < 0.16 && worldPhi.abs() < 0.22) {
          final cb = (((dAng * 40).floor() + (worldPhi * 40).floor()) & 1) == 0;
          out.setPixelRgb(u, v, cb ? 245 : 30, cb ? 230 : 25, cb ? 40 : 210);
          continue;
        }
      }

      final tx = ((worldTheta + math.pi) / (2 * math.pi)) * tw;
      final ty = (((worldPhi + math.pi / 2) / math.pi) * th).clamp(0.0, th - 1.001);
      final x0 = tx.floor() % tw;
      final x1 = (x0 + 1) % tw;
      final y0 = ty.floor();
      final y1 = math.min(th - 1, y0 + 1);
      final fx = tx - tx.floor();
      final fy = ty - y0;

      final p00 = wallTexture.getPixel(x0 < 0 ? x0 + tw : x0, y0);
      final p10 = wallTexture.getPixel(x1 < 0 ? x1 + tw : x1, y0);
      final p01 = wallTexture.getPixel(x0 < 0 ? x0 + tw : x0, y1);
      final p11 = wallTexture.getPixel(x1 < 0 ? x1 + tw : x1, y1);

      final w00 = (1 - fx) * (1 - fy);
      final w10 = fx * (1 - fy);
      final w01 = (1 - fx) * fy;
      final w11 = fx * fy;
      out.setPixelRgb(
        u,
        v,
        (p00.r * w00 + p10.r * w10 + p01.r * w01 + p11.r * w11).round(),
        (p00.g * w00 + p10.g * w10 + p01.g * w01 + p11.g * w11).round(),
        (p00.b * w00 + p10.b * w10 + p01.b * w01 + p11.b * w11).round(),
      );
    }
  }
  return out;
}

img.Image _buildWallTexture({
  int width = 1440,
  int height = 720,
  bool lowTexture = false,
}) {
  final tex = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    final phi = (y / height) * math.pi - math.pi / 2;
    for (var x = 0; x < width; x++) {
      final theta = (x / width) * 2 * math.pi - math.pi;
      if (lowTexture) {
        final v = (178 + 6 * math.sin(2 * theta) + 4 * math.cos(3 * phi)).round();
        tex.setPixelRgb(x, y, v, v - 3, v - 8);
      } else {
        final r = (75 + 45 * math.sin(theta + 0.4) + 35 * math.cos(2 * phi)).round().clamp(20, 235);
        final g = (85 + 40 * math.cos(2 * theta - 0.3) + 25 * math.sin(phi)).round().clamp(20, 235);
        final b = (110 + 45 * math.sin(3 * theta + 0.9)).round().clamp(20, 235);
        tex.setPixelRgb(x, y, r, g, b);
      }
    }
  }

  final rng = math.Random(lowTexture ? 99 : 2026);
  final count = lowTexture ? 14 : 320;
  for (var i = 0; i < count; i++) {
    final cx = rng.nextInt(width);
    final cy = (height * 0.20 + rng.nextDouble() * height * 0.60).round();
    final rw = 10 + rng.nextInt(24);
    final rh = 10 + rng.nextInt(24);
    final r = lowTexture ? 160 + rng.nextInt(22) : 30 + rng.nextInt(220);
    final g = lowTexture ? 158 + rng.nextInt(22) : 30 + rng.nextInt(220);
    final b = lowTexture ? 154 + rng.nextInt(22) : 30 + rng.nextInt(220);

    void stamp(int sx, int sy, int sw, int sh, int cr, int cg, int cb) {
      for (var dy = -sh ~/ 2; dy <= sh ~/ 2; dy++) {
        final yy = sy + dy;
        if (yy < 0 || yy >= height) continue;
        for (var dx = -sw ~/ 2; dx <= sw ~/ 2; dx++) {
          final xx = (sx + dx) % width;
          tex.setPixelRgb(xx < 0 ? xx + width : xx, yy, cr, cg, cb);
        }
      }
    }

    stamp(cx, cy, rw, rh, r, g, b);
    stamp(
      cx + rng.nextInt(5) - 2,
      cy + rng.nextInt(5) - 2,
      math.max(4, rw ~/ 2),
      math.max(4, rh ~/ 2),
      lowTexture ? r - 12 : 255 - r,
      lowTexture ? g - 12 : (g + 115) % 255,
      lowTexture ? b - 12 : 255 - b,
    );
  }
  return tex;
}

class _BenchmarkMetrics {
  const _BenchmarkMetrics({
    required this.scenario,
    required this.profile,
    required this.totalFrames,
    required this.alignedFrames,
    required this.adjacentAlignedPairs,
    required this.adjacentTotalPairs,
    required this.meanReprojErrorPx,
    required this.connectedComponents,
    required this.processingMs,
    required this.status,
    required this.failureCategories,
  });

  final String scenario;
  final CaptureEnvironmentProfile profile;
  final int totalFrames;
  final int alignedFrames;
  final int adjacentAlignedPairs;
  final int adjacentTotalPairs;
  final double meanReprojErrorPx;
  final int connectedComponents;
  final int processingMs;
  final StitchingStatus status;
  final Map<String, int> failureCategories;
}

class _TestPerm implements CameraPermissionGateway {
  @override
  Future<CameraPermissionState> checkCameraPermission() async =>
      CameraPermissionState.granted;
  @override
  Future<CameraPermissionState> requestCameraPermission() async =>
      CameraPermissionState.granted;
  @override
  Future<bool> openSystemAppSettings() async => true;
}

class _TestCam implements CameraGateway {
  _TestCam(this.dir, {required this.cal, this.textureScore = 0.65});
  final Directory dir;
  final CameraCalibrationInfo cal;
  double textureScore;
  bool _init = false;
  bool _locked = false;
  int _count = 0;

  @override
  bool get isInitialized => _init;
  @override
  CameraController? get controller => null;
  @override
  bool get isExposureLocked => _locked;
  @override
  double get previewAspectRatio => 3 / 4;
  @override
  CameraCalibrationInfo get calibration => cal;

  @override
  Future<void> initialize({
    ResolutionPreset preset = ResolutionPreset.high,
    bool preferBackCamera = true,
  }) async =>
      _init = true;

  @override
  Future<CameraCaptureResult> capturePhoto() async {
    _count++;
    final canvas = img.Image(width: 240, height: 320);
    img.fill(canvas, color: img.ColorRgb8(45 + _count * 35, 110, 200));
    final f = File(p.join(dir.path, 'cap_m11_$_count.jpg'));
    await f.writeAsBytes(img.encodeJpg(canvas, quality: 92));
    return CameraCaptureResult(
      tempFile: f,
      width: 240,
      height: 320,
      capturedAt: DateTime.now().toUtc(),
      estimatedHorizontalFovDeg: cal.portraitHorizontalFovDeg,
      estimatedVerticalFovDeg: cal.portraitVerticalFovDeg,
      cameraOrientation: 'portrait',
      fovSource: cal.source,
      exposureLocked: _locked,
      meanLuminance: 120.0,
      textureScore: textureScore,
    );
  }

  @override
  Future<void> setExposureAndFocusLock(bool locked) async => _locked = locked;
  @override
  Future<void> dispose() async => _init = false;
}

class _ControllableOrientation implements OrientationSensorGateway {
  final _ctrl = StreamController<DeviceOrientationReading>.broadcast();
  DeviceOrientationReading _latest = DeviceOrientationReading(
    yawDeg: 0,
    pitchDeg: 0,
    rollDeg: 0,
    angularVelocityDegPerSec: 0,
    timestamp: DateTime.now(),
    isSensorLive: true,
  );

  @override
  Stream<DeviceOrientationReading> get orientationStream => _ctrl.stream;
  @override
  DeviceOrientationReading get latestReading => _latest;

  void emit({
    required double yaw,
    double pitch = 0,
    double roll = 0,
    double speedDegPerSec = 0,
  }) {
    _latest = DeviceOrientationReading(
      yawDeg: yaw,
      pitchDeg: pitch,
      rollDeg: roll,
      angularVelocityDegPerSec: speedDegPerSec,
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
  group('Task B & G — Adaptive Profiles & Hardware FOV Adaptation', () {
    test('dynamically adapts target count when actual hardware FOV is narrower than 54°', () {
      const narrowPhone = CameraCalibrationInfo(
        portraitHorizontalFovDeg: 46.0,
        portraitVerticalFovDeg: 60.0,
        isHardwareCalibrated: true,
        source: 'android_camera2_characteristics',
        focalLengthMm: 5.4,
        sensorWidthMm: 5.7,
        sensorHeightMm: 4.3,
      );
      const widePhone = CameraCalibrationInfo(
        portraitHorizontalFovDeg: 64.0,
        portraitVerticalFovDeg: 78.0,
        isHardwareCalibrated: true,
        source: 'android_camera2_characteristics',
      );

      final planNarrow = GuidedCapturePlan.forMode(
        CaptureMode.horizontalRing360,
        profileConfig: CaptureProfileCatalog.smallIndoor,
        calibration: narrowPhone,
      );
      final planWide = GuidedCapturePlan.forMode(
        CaptureMode.horizontalRing360,
        profileConfig: CaptureProfileCatalog.smallIndoor,
        calibration: widePhone,
      );

      // Narrow 46° phone must compute denser targets to preserve >=59% Small Indoor overlap.
      expect(planNarrow.totalTargets, greaterThan(planWide.totalTargets));
      expect(planNarrow.nominalHorizontalOverlapRatio, greaterThanOrEqualTo(0.59));
      expect(planWide.totalTargets, 18); // ceil(360 / 20)
    });

    test('multi-row sphere profile respects custom elevation rows, zenith, and nadir toggles', () {
      final customProfile = CaptureProfileCatalog.smallIndoor.copyWith(
        horizontalStepDeg: 21.0,
        elevationRowsDeg: [0.0, 40.0, -40.0],
        includeZenith: true,
        includeNadir: false,
      );
      final plan = GuidedCapturePlan.forMode(
        CaptureMode.multiRowSphere,
        profileConfig: customProfile,
      );

      expect(plan.targets.any((t) => t.row == CaptureRow.zenith), isTrue);
      expect(plan.targets.any((t) => t.row == CaptureRow.nadir), isFalse);
      expect(plan.mode.supportsFullSphereCoverage, isTrue);
    });
  });

  group('Task D — Progressive Spherical Preview Renderer', () {
    test('starts completely dark, reveals captured spherical regions accurately, and reverts on Undo', () async {
      final tmp = await Directory.systemTemp.createTemp('mazphere_prog_prev_');
      addTearDown(() => tmp.delete(recursive: true));

      final renderer = ProgressiveSphereRenderer(
        canvasWidth: 360,
        canvasHeight: 180,
        maxPatchLongEdge: 120,
      );

      // 1. Initial state MUST be 100% dark (0 covered pixels).
      expect(renderer.snapshot.isCompletelyDark, isTrue);
      expect(renderer.snapshot.coveredPixelCount, 0);

      // Create two bright colored synthetic captured photos at yaw 0° and yaw 25°.
      final img1 = img.Image(width: 180, height: 240);
      img.fill(img1, color: img.ColorRgb8(0, 210, 240));
      final f1Path = p.join(tmp.path, 'p1.jpg');
      await File(f1Path).writeAsBytes(img.encodeJpg(img1, quality: 90));

      final img2 = img.Image(width: 180, height: 240);
      img.fill(img2, color: img.ColorRgb8(240, 180, 40));
      final f2Path = p.join(tmp.path, 'p2.jpg');
      await File(f2Path).writeAsBytes(img.encodeJpg(img2, quality: 90));

      final frame1 = CapturedFrame(
        id: 'f1',
        sequenceIndex: 1,
        filePath: f1Path,
        capturedAt: DateTime.now().toUtc(),
        yawDeg: 0.0,
        pitchDeg: 0.0,
        rollDeg: 0.0,
        width: 180,
        height: 240,
        fileSizeBytes: await File(f1Path).length(),
        horizontalFovDeg: 54.0,
        verticalFovDeg: 68.0,
      );
      final frame2 = CapturedFrame(
        id: 'f2',
        sequenceIndex: 2,
        filePath: f2Path,
        capturedAt: DateTime.now().toUtc(),
        yawDeg: 25.0,
        pitchDeg: 0.0,
        rollDeg: 0.0,
        width: 180,
        height: 240,
        fileSizeBytes: await File(f2Path).length(),
        horizontalFovDeg: 54.0,
        verticalFovDeg: 68.0,
      );

      // 2. Capture frame 1 at yaw 0° => center (x=180, y=90) lights up cyan; opposite side (x=10, y=90) stays dark!
      final snap1 = await renderer.addFrame(frame1, decodeToUiImage: false);
      expect(snap1.isCompletelyDark, isFalse);
      expect(snap1.coveredPixelCount, greaterThan(1000));
      final centerIdx = (90 * 360 + 180) * 4;
      expect(snap1.rgbaBytes[centerIdx + 2], greaterThan(180)); // Bright blue/cyan at 0°
      final darkOppIdx = (90 * 360 + 10) * 4;
      expect(snap1.rgbaBytes[darkOppIdx], equals(5)); // Dark Midnight Navy at ±180°
      expect(snap1.rgbaBytes[darkOppIdx + 1], equals(8));
      expect(snap1.rgbaBytes[darkOppIdx + 2], equals(17));

      // 3. Capture frame 2 at yaw +25° => covered pixels grow while frame 1 stays visible!
      final snap2 = await renderer.addFrame(frame2, decodeToUiImage: false);
      expect(snap2.coveredPixelCount, greaterThan(snap1.coveredPixelCount));
      final rightIdx = (90 * 360 + 215) * 4; // +35° right of center covered by frame 2
      expect(snap2.rgbaBytes[rightIdx], greaterThan(180)); // Warm amber from frame 2

      // 4. Undo frame 2 => region returns cleanly to dark and pixel count returns to snap1!
      final snapUndo = await renderer.removeFrame('f2', decodeToUiImage: false);
      expect(snapUndo.coveredPixelCount, equals(snap1.coveredPixelCount));
      expect(snapUndo.rgbaBytes[rightIdx], equals(5)); // Back to dark!

      // ignore: avoid_print
      print(
        'PREVIEW_PERF: frame1=${snap1.lastRenderDurationMs}ms, '
        'frame2=${snap2.lastRenderDurationMs}ms, undo=${snapUndo.lastRenderDurationMs}ms, '
        'coverage=${(snap2.coverageRatio * 100).toStringAsFixed(1)}%',
      );

      renderer.dispose();
    });
  });

  group('Task E & F — Stability Gating, Pause/Resume & Warnings', () {
    test('blocks auto-capture while moving, respects pause/resume, and flags low texture', () async {
      final tmp = await Directory.systemTemp.createTemp('mazphere_ctrl_m11_');
      addTearDown(() => tmp.delete(recursive: true));

      final storage = LocalStorageService(rootOverride: tmp);
      final cam = _TestCam(
        tmp,
        cal: CameraCalibrationInfo.fallback(),
        textureScore: 0.09, // Low texture wall
      );
      final sensor = _ControllableOrientation();

      final ctrl = GuidedCaptureController(
        permissionGateway: _TestPerm(),
        cameraGateway: cam,
        orientationGateway: sensor,
        storageRepository: storage,
        initialMode: CaptureMode.horizontalRing360,
        initialProfile: CaptureEnvironmentProfile.smallIndoor,
        decodePreviewToUiImage: false,
      );

      await ctrl.initialize();
      ctrl.setAutoCaptureEnabled(true);

      // Moving too fast while aligned MUST NOT start dwell or auto-capture.
      sensor.emit(yaw: 0, pitch: 0, roll: 0, speedDegPerSec: 38.0);
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.alignmentGuidance.isAligned, isTrue);
      expect(ctrl.alignmentGuidance.isSteady, isFalse);
      expect(ctrl.alignmentGuidance.isReadyForAutoCapture, isFalse);
      expect(ctrl.autoCaptureDwellProgress, 0.0);

      // Pause blocks manual capture safely.
      ctrl.togglePaused();
      expect(ctrl.isPaused, isTrue);
      expect(await ctrl.captureCurrentTarget(), isNull);
      ctrl.togglePaused();

      // Capture on low-texture wall emits actionable warning (does not fake confidence).
      sensor.emit(yaw: 0, pitch: 0, roll: 0, speedDegPerSec: 2.0);
      await Future<void>.delayed(Duration.zero);
      final f1 = await ctrl.captureCurrentTarget();
      expect(f1, isNotNull);
      expect(ctrl.liveCaptureWarning, contains('Low visual texture'));
      expect(ctrl.isExposureLocked, isFalse); // Small Indoor keeps AE unlocked by default!

      // Immediate second manual tap within 350ms cooldown is prevented (no duplicate shot!).
      final dup = await ctrl.captureCurrentTarget();
      expect(dup, isNull);

      ctrl.dispose();
    });
  });

  group('Task H — Comparative Benchmark Across All 3 Profiles & 6 Scenarios', () {
    late img.Image richTex;
    late img.Image lowTex;

    setUpAll(() {
      richTex = _buildWallTexture(width: 1440, height: 720, lowTexture: false);
      lowTex = _buildWallTexture(width: 1440, height: 720, lowTexture: true);
    });

    Future<_BenchmarkMetrics> runScenario({
      required String name,
      required CaptureEnvironmentProfile profile,
      required img.Image texture,
      required double wallRadiusM,
      required double pivotOffsetM,
      double spanDeg = 120.0,
      double? nearbyObjectYawDeg,
      bool hasMovingObject = false,
    }) async {
      final tmp = await Directory.systemTemp.createTemp('mazphere_bench_');
      try {
        final storage = LocalStorageService(rootOverride: tmp);
        await storage.initialize();
        final cfg = CaptureProfileCatalog.forProfile(profile);
        final step = cfg.horizontalStepDeg;
        final count = math.max(3, (spanDeg / step).ceil() + 1);

        final session = await storage.createSession(
          CaptureMode.wideArc180,
          profile: profile,
        );

        for (var i = 0; i < count; i++) {
          final yaw = i * step;
          final frameImg = _render3dRoomFrame(
            wallTexture: texture,
            yawDeg: yaw,
            pitchDeg: 0.0,
            wallRadiusM: wallRadiusM,
            pivotOffsetM: pivotOffsetM,
            horizontalFovDeg: 54.0,
            nearbyObjectYawDeg: nearbyObjectYawDeg,
            movingObjectYawDeg: hasMovingObject ? (20.0 + i * 16.0) : null,
          );
          final tmpFile = File(p.join(tmp.path, 's_${profile.id}_$i.jpg'));
          await tmpFile.writeAsBytes(img.encodeJpg(frameImg, quality: 92));
          await storage.saveSourceFrame(
            sessionId: session.id,
            temporaryCaptureFile: tmpFile,
            sequenceIndex: i + 1,
            yawDeg: yaw,
            pitchDeg: 0.0,
            rollDeg: 0.0,
            width: 260,
            height: 195,
            horizontalFovDeg: 54.0,
            verticalFovDeg: 42.0,
          );
        }

        final coord = StitchingCoordinator(
          storageRepository: storage,
          primaryEngine: const DartSphericalStitchingEngine(),
          validator: const EquirectangularValidator(),
        );
        final loaded = (await storage.getSession(session.id))!;
        final res = await coord.processSession(
          loaded,
          equirectangularWidth: 512,
          maxWorkingLongEdge: 260,
        );

        final pairs = res.metadata?.pairDiagnostics ??
            ((res.failure?.diagnostics['pairDiagnostics'] as List<dynamic>? ??
                    const [])
                .whereType<Map>()
                .map(
                  (m) => PairOverlapDiagnostic.fromJson(
                    Map<String, dynamic>.from(m),
                  ),
                )
                .toList());

        final adjacentPairs = pairs
            .where((d) => (d.frameIndexB - d.frameIndexA).abs() == 1)
            .toList();
        final adjAligned = adjacentPairs.where((d) => d.aligned).length;
        final failCats = <String, int>{};
        for (final d in adjacentPairs) {
          failCats[d.category.name] = (failCats[d.category.name] ?? 0) + 1;
        }

        final meanErr = (res.metadata?.diagnostics['meanReprojectionErrorPx']
                    as num?)
                ?.toDouble() ??
            double.nan;
        final compCount = res.metadata?.connectedComponentCount ??
            (res.failure?.diagnostics['connectedComponentCount'] as num?)
                ?.toInt() ??
            count;

        return _BenchmarkMetrics(
          scenario: name,
          profile: profile,
          totalFrames: count,
          alignedFrames: res.metadata?.alignedFrameCount ?? 0,
          adjacentAlignedPairs: adjAligned,
          adjacentTotalPairs: adjacentPairs.length,
          meanReprojErrorPx: meanErr,
          connectedComponents: compCount,
          processingMs: res.metadata?.processingDurationMs ?? 0,
          status: res.status,
          failureCategories: failCats,
        );
      } finally {
        await tmp.delete(recursive: true);
      }
    }

    test('runs all 6 required scenarios across Small Indoor, Large Indoor, and Outdoor profiles', () async {
      final results = <_BenchmarkMetrics>[];
      final scenarios = [
        (
          '1_Small_Indoor_1.25m',
          richTex,
          1.25,
          0.11,
          null as double?,
          false,
        ),
        (
          '2_Large_Indoor_3.5m',
          richTex,
          3.5,
          0.06,
          null as double?,
          false,
        ),
        (
          '3_Outdoor_50m',
          richTex,
          50.0,
          0.02,
          null as double?,
          false,
        ),
        (
          '4_Low_Texture_Walls',
          lowTex,
          2.0,
          0.05,
          null as double?,
          false,
        ),
        (
          '5_Nearby_Object_0.72m',
          richTex,
          3.0,
          0.10,
          45.0 as double?,
          false,
        ),
        (
          '6_Moving_Object',
          richTex,
          4.0,
          0.03,
          null as double?,
          true,
        ),
      ];

      for (final sc in scenarios) {
        for (final prof in CaptureEnvironmentProfile.values) {
          results.add(
            await runScenario(
              name: sc.$1,
              profile: prof,
              texture: sc.$2,
              wallRadiusM: sc.$3,
              pivotOffsetM: sc.$4,
              nearbyObjectYawDeg: sc.$5,
              hasMovingObject: sc.$6,
            ),
          );
        }
      }

      // Print clean comparative matrix for Milestone 1.1 engineering report.
      // ignore: avoid_print
      print('\n=== MILESTONE 1.1 COMPARATIVE BENCHMARK (3 PROFILES x 6 SCENARIOS) ===');
      for (final r in results) {
        final matchRate = r.adjacentTotalPairs == 0
            ? 0.0
            : (r.adjacentAlignedPairs / r.adjacentTotalPairs) * 100.0;
        final errStr = r.meanReprojErrorPx.isFinite
            ? r.meanReprojErrorPx.toStringAsFixed(2)
            : 'N/A';
        // ignore: avoid_print
        print(
          '${r.scenario.padRight(23)} | ${r.profile.label.padRight(12)} | '
          'aligned ${r.alignedFrames}/${r.totalFrames} | '
          'adjMatch ${r.adjacentAlignedPairs}/${r.adjacentTotalPairs} (${matchRate.toStringAsFixed(0)}%) | '
          'err ${errStr}px | comp ${r.connectedComponents} | '
          '${r.processingMs}ms | ${r.status.name} | cats=${r.failureCategories}',
        );
      }

      // Key scientific assertions across all 6 scenarios:
      // 1. Small Indoor profile aligns small 1.25 m room cleanly in 1 connected component
      //    with lower reprojection error than wider Outdoor 28° spacing.
      final smallInSmall = results.firstWhere(
        (r) =>
            r.scenario == '1_Small_Indoor_1.25m' &&
            r.profile == CaptureEnvironmentProfile.smallIndoor,
      );
      final outdoorInSmall = results.firstWhere(
        (r) =>
            r.scenario == '1_Small_Indoor_1.25m' &&
            r.profile == CaptureEnvironmentProfile.outdoor,
      );
      expect(smallInSmall.alignedFrames, equals(smallInSmall.totalFrames));
      expect(smallInSmall.connectedComponents, equals(1));
      expect(
        smallInSmall.meanReprojErrorPx,
        lessThan(outdoorInSmall.meanReprojErrorPx),
      );

      // 2. Large indoor & outdoor scenes align reliably with Small/Large profiles.
      final largeInLarge = results.firstWhere(
        (r) =>
            r.scenario == '2_Large_Indoor_3.5m' &&
            r.profile == CaptureEnvironmentProfile.largeIndoor,
      );
      expect(largeInLarge.alignedFrames, equals(largeInLarge.totalFrames));
      expect(largeInLarge.status, StitchingStatus.success);

      final outdoorSmall = results.firstWhere(
        (r) =>
            r.scenario == '3_Outdoor_50m' &&
            r.profile == CaptureEnvironmentProfile.smallIndoor,
      );
      final outdoorLarge = results.firstWhere(
        (r) =>
            r.scenario == '3_Outdoor_50m' &&
            r.profile == CaptureEnvironmentProfile.largeIndoor,
      );
      expect(outdoorSmall.alignedFrames, equals(outdoorSmall.totalFrames));
      expect(outdoorLarge.alignedFrames, equals(outdoorLarge.totalFrames));

      // 3. Low-texture walls honestly diagnose `insufficientTexture` without faking alignment.
      final lowTexResults =
          results.where((r) => r.scenario == '4_Low_Texture_Walls').toList();
      for (final r in lowTexResults) {
        expect(r.status, StitchingStatus.failed);
        expect(r.failureCategories['insufficientTexture'], greaterThan(0));
      }

      // 4. Nearby 0.72 m object & giant moving object honestly trigger `excessiveParallax` diagnostics.
      final nearbySmall = results.firstWhere(
        (r) =>
            r.scenario == '5_Nearby_Object_0.72m' &&
            r.profile == CaptureEnvironmentProfile.smallIndoor,
      );
      expect(nearbySmall.failureCategories['excessiveParallax'], greaterThan(0));

      final movingSmall = results.firstWhere(
        (r) =>
            r.scenario == '6_Moving_Object' &&
            r.profile == CaptureEnvironmentProfile.smallIndoor,
      );
      expect(movingSmall.failureCategories['excessiveParallax'], greaterThan(0));
    });
  });
}
