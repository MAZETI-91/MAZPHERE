import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mazphere/core/models/capture_models.dart';
import 'package:mazphere/core/models/panorama_models.dart';
import 'package:mazphere/features/gallery/data/local_storage_service.dart';
import 'package:mazphere/features/panorama_processing/data/dart_spherical_stitching_engine.dart';
import 'package:mazphere/features/panorama_processing/data/stitching_coordinator.dart';
import 'package:mazphere/features/panorama_processing/domain/equirectangular_validator.dart';
import 'package:path/path.dart' as p;

/// Procedurally renders a rich, non-repeating 360° × 180° synthetic spherical scene
/// with unique textured landmarks at every azimuth (like real photography)
/// and exact seamless wraparound continuity at ±180°.
img.Image _buildSynthetic360World({int width = 1440, int height = 720}) {
  final world = img.Image(width: width, height: height);
  // Base sky-horizon-ground gradient with periodic mountain contour (2π-periodic).
  for (var y = 0; y < height; y++) {
    final phi = (y / height) * math.pi - math.pi / 2;
    for (var x = 0; x < width; x++) {
      final theta = (x / width) * 2 * math.pi - math.pi;
      final horizonPhi = 0.045 * math.sin(2 * theta) +
          0.03 * math.cos(5 * theta + 0.7) +
          0.018 * math.sin(9 * theta - 0.3);

      int r, g, b;
      if (phi < horizonPhi) {
        final skyT = ((phi + math.pi / 2) / (math.pi / 2)).clamp(0.0, 1.0);
        final cloud = (math.sin(3 * theta + 0.4) * math.cos(5 * phi) +
                0.5 * math.cos(7 * theta - 6 * phi))
            .clamp(-1.0, 1.0);
        final boost = cloud > 0.2 ? ((cloud - 0.2) * 75).round() : 0;
        r = (25 + skyT * 65 + boost).round().clamp(0, 255);
        g = (60 + skyT * 100 + boost).round().clamp(0, 255);
        b = (140 + skyT * 85 + boost).round().clamp(0, 255);
      } else {
        final groundT = ((phi - horizonPhi) / (math.pi / 2)).clamp(0.0, 1.0);
        r = (65 + 45 * math.sin(theta + 0.5) + groundT * 40).round().clamp(0, 255);
        g = (85 + 35 * math.cos(2 * theta - 0.3) + groundT * 30).round().clamp(0, 255);
        b = (60 + 30 * math.sin(3 * theta + 1.2) + groundT * 25).round().clamp(0, 255);
      }
      world.setPixelRgb(x, y, r, g, b);
    }
  }

  // Stamp 240 unique, high-contrast seeded geometric landmarks (blocks, rings, crosses,
  // triangles) wrapping cleanly modulo `width` so every 15° sector has distinct non-repeating
  // corners for genuine feature matching across the full 360° sphere.
  final rng = math.Random(1337);
  void drawWrappedRect(int cx, int cy, int rw, int rh, int r, int g, int b) {
    for (var dy = -rh ~/ 2; dy <= rh ~/ 2; dy++) {
      final yy = cy + dy;
      if (yy < 0 || yy >= height) continue;
      for (var dx = -rw ~/ 2; dx <= rw ~/ 2; dx++) {
        final xx = (cx + dx) % width;
        world.setPixelRgb(xx < 0 ? xx + width : xx, yy, r, g, b);
      }
    }
  }

  for (var i = 0; i < 280; i++) {
    final cx = rng.nextInt(width);
    // Concentrate landmarks across the horizon band (-50°..+50°) plus some across full height.
    final cy = i < 220
        ? (height * 0.24 + rng.nextDouble() * height * 0.52).round()
        : rng.nextInt(height);
    final rw = 10 + rng.nextInt(26);
    final rh = 10 + rng.nextInt(26);
    final r = 35 + rng.nextInt(215);
    final g = 35 + rng.nextInt(215);
    final b = 35 + rng.nextInt(215);
    drawWrappedRect(cx, cy, rw, rh, r, g, b);
    // Add contrasting inner corner motif for sharp Harris response & unique patch signature.
    drawWrappedRect(
      cx + rng.nextInt(7) - 3,
      cy + rng.nextInt(7) - 3,
      math.max(4, rw ~/ 2),
      math.max(4, rh ~/ 2),
      255 - r,
      (g + 120) % 255,
      255 - b,
    );
  }
  return world;
}

/// Renders a physically accurate perspective camera frame looking in direction (yawDeg, pitchDeg)
/// from the synthetic 360° world with given horizontal FOV.
img.Image _renderPerspectiveView({
  required img.Image world,
  required double yawDeg,
  required double pitchDeg,
  int width = 300,
  int height = 225,
  double horizontalFovDeg = 64.0,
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

  final ww = world.width;
  final wh = world.height;

  for (var v = 0; v < height; v++) {
    for (var u = 0; u < width; u++) {
      // Camera local ray (+X right, +Y down, +Z forward)
      final lx = (u - cx) / f;
      final ly = (v - cy) / f;
      const lz = 1.0;
      final norm = math.sqrt(lx * lx + ly * ly + lz * lz);
      final rx = lx / norm;
      final ry = ly / norm;
      final rz = lz / norm;

      // Apply camera-to-world pitch (positive pitch tilts camera up -> -Y) then yaw (right -> +X)
      final px = rx;
      final py = cpitch * ry - spitch * rz;
      final pz = spitch * ry + cpitch * rz;

      final wx = cyaw * px + syaw * pz;
      final wy = py;
      final wz = -syaw * px + cyaw * pz;

      final theta = math.atan2(wx, wz); // [-pi, pi]
      final phi = math.asin(wy.clamp(-1.0, 1.0)); // [-pi/2, pi/2]

      final eqXf = ((theta + math.pi) / (2 * math.pi)) * ww;
      final eqYf = (((phi + math.pi / 2) / math.pi) * wh).clamp(0.0, (wh - 1.001));
      final x0 = eqXf.floor() % ww;
      final x1 = (x0 + 1) % ww;
      final y0 = eqYf.floor();
      final y1 = math.min(wh - 1, y0 + 1);
      final fx = eqXf - eqXf.floor();
      final fy = eqYf - y0;

      final p00 = world.getPixel(x0 < 0 ? x0 + ww : x0, y0);
      final p10 = world.getPixel(x1 < 0 ? x1 + ww : x1, y0);
      final p01 = world.getPixel(x0 < 0 ? x0 + ww : x0, y1);
      final p11 = world.getPixel(x1 < 0 ? x1 + ww : x1, y1);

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

void main() {
  late Directory tempRoot;
  late LocalStorageService storage;
  late StitchingCoordinator coordinator;
  late img.Image syntheticWorld;

  setUpAll(() {
    syntheticWorld = _buildSynthetic360World(width: 1440, height: 720);
  });

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('mazphere_stitch_test_');
    storage = LocalStorageService(rootOverride: tempRoot);
    await storage.initialize();
    coordinator = StitchingCoordinator(
      storageRepository: storage,
      primaryEngine: const DartSphericalStitchingEngine(),
      validator: const EquirectangularValidator(),
    );
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test('End-to-end 360° horizontal ring stitches all 12 frames, closes loop, passes 2:1 & wraparound, preserves originals', () async {
    final session = await storage.createSession(CaptureMode.horizontalRing360);
    final originalByteLengths = <String, int>{};

    for (var i = 0; i < 12; i++) {
      final yaw = i * 30.0;
      final frameImg = _renderPerspectiveView(
        world: syntheticWorld,
        yawDeg: yaw,
        pitchDeg: 0.0,
        width: 280,
        height: 210,
        horizontalFovDeg: 64.0,
      );
      final tmpFile = File(p.join(tempRoot.path, 'ring_$i.jpg'));
      await tmpFile.writeAsBytes(img.encodeJpg(frameImg, quality: 94));
      final saved = await storage.saveSourceFrame(
        sessionId: session.id,
        temporaryCaptureFile: tmpFile,
        sequenceIndex: i + 1,
        yawDeg: yaw,
        pitchDeg: 0.0,
        rollDeg: 0.0,
        width: 280,
        height: 210,
        horizontalFovDeg: 64.0,
        verticalFovDeg: 50.0,
      );
      originalByteLengths[saved.filePath] = await File(saved.filePath).length();
    }

    final loadedSession = (await storage.getSession(session.id))!;
    final result = await coordinator.processSession(
      loadedSession,
      equirectangularWidth: 720,
      maxWorkingLongEdge: 280,
    );

    expect(
      result.status,
      StitchingStatus.success,
      reason:
          'aligned=${result.metadata?.alignedFrameCount}/${result.metadata?.sourceFrameCount}, '
          'failed=${result.metadata?.failedFrameIndices}, diag=${result.metadata?.diagnostics ?? result.failure?.diagnostics}',
    );
    expect(result.hasOutput, isTrue);
    expect(result.metadata, isNotNull);

    final meta = result.metadata!;
    expect(meta.alignedFrameCount, 12);
    expect(meta.failedFrameIndices, isEmpty);
    expect(meta.width, 720);
    expect(meta.height, 360);
    expect(meta.validation.isValidImage, isTrue);
    expect(meta.validation.matchesTwoToOneRatio, isTrue);
    expect(meta.validation.horizontalCoverageDeg, greaterThanOrEqualTo(350.0));
    expect(meta.validation.wraparoundChecked, isTrue);
    expect(meta.validation.wraparoundContinuityPassed, isTrue);

    // Honesty check: horizontal 360° ring MUST NOT claim complete sphere.
    expect(meta.validation.isCompleteSphere, isFalse);
    expect(
      meta.validation.coverageClassification,
      CoverageClassification.horizontal360Only,
    );
    expect(await File(meta.equirectangularPath).exists(), isTrue);

    // Originals remain completely intact!
    for (final entry in originalByteLengths.entries) {
      final f = File(entry.key);
      expect(await f.exists(), isTrue);
      expect(await f.length(), entry.value);
    }
  });

  test('Partial stitching cleanly isolates unmatched frame instead of hiding failure', () async {
    final session = await storage.createSession(CaptureMode.wideArc180);

    // 3 genuinely overlapping frames (0°, 28°, 56°)
    for (var i = 0; i < 3; i++) {
      final frameImg = _renderPerspectiveView(
        world: syntheticWorld,
        yawDeg: i * 28.0,
        pitchDeg: 0.0,
        width: 280,
        height: 210,
        horizontalFovDeg: 64.0,
      );
      final tmp = File(p.join(tempRoot.path, 'part_$i.jpg'));
      await tmp.writeAsBytes(img.encodeJpg(frameImg, quality: 94));
      await storage.saveSourceFrame(
        sessionId: session.id,
        temporaryCaptureFile: tmp,
        sequenceIndex: i + 1,
        yawDeg: i * 28.0,
        pitchDeg: 0.0,
        rollDeg: 0.0,
        width: 280,
        height: 210,
        horizontalFovDeg: 64.0,
      );
    }

    // 4th frame: flat featureless wall that cannot be matched
    final blankImg = img.Image(width: 280, height: 210);
    img.fill(blankImg, color: img.ColorRgb8(120, 120, 125));
    final tmpBlank = File(p.join(tempRoot.path, 'part_blank.jpg'));
    await tmpBlank.writeAsBytes(img.encodeJpg(blankImg, quality: 90));
    await storage.saveSourceFrame(
      sessionId: session.id,
      temporaryCaptureFile: tmpBlank,
      sequenceIndex: 4,
      yawDeg: 180.0,
      pitchDeg: 0.0,
      rollDeg: 0.0,
      width: 280,
      height: 210,
      horizontalFovDeg: 64.0,
    );

    final loaded = (await storage.getSession(session.id))!;
    final result = await coordinator.processSession(
      loaded,
      equirectangularWidth: 640,
      maxWorkingLongEdge: 280,
    );

    expect(
      result.status,
      StitchingStatus.partial,
      reason:
          'aligned=${result.metadata?.alignedFrameCount}, fail=${result.failure?.code}:${result.failure?.message}, diag=${result.metadata?.diagnostics ?? result.failure?.diagnostics}',
    );
    expect(result.metadata, isNotNull);
    expect(result.metadata!.alignedFrameCount, 3);
    expect(result.metadata!.failedFrameIndices, equals([3]));
    expect(result.metadata!.validation.isCompleteSphere, isFalse);
    expect(
      result.metadata!.validation.coverageClassification,
      CoverageClassification.partialPanorama,
    );
  });

  test('Non-overlapping images fail cleanly without generating misleading output', () async {
    final session = await storage.createSession(CaptureMode.wideArc180);

    // Two opposite directions (0° and 180°) with zero visual overlap
    for (final entry in [(0, 0.0), (1, 180.0)]) {
      final frameImg = _renderPerspectiveView(
        world: syntheticWorld,
        yawDeg: entry.$2,
        pitchDeg: 0.0,
        width: 260,
        height: 195,
        horizontalFovDeg: 58.0,
      );
      final tmp = File(p.join(tempRoot.path, 'disjoint_${entry.$1}.jpg'));
      await tmp.writeAsBytes(img.encodeJpg(frameImg, quality: 92));
      await storage.saveSourceFrame(
        sessionId: session.id,
        temporaryCaptureFile: tmp,
        sequenceIndex: entry.$1 + 1,
        yawDeg: entry.$2,
        pitchDeg: 0.0,
        rollDeg: 0.0,
        width: 260,
        height: 195,
        horizontalFovDeg: 58.0,
      );
    }

    final loaded = (await storage.getSession(session.id))!;
    final result = await coordinator.processSession(
      loaded,
      equirectangularWidth: 512,
      maxWorkingLongEdge: 260,
    );

    expect(result.status, StitchingStatus.failed);
    expect(result.hasOutput, isFalse);
    expect(result.metadata, isNull);
    expect(result.failure, isNotNull);
    expect(await storage.listPanoramas(), isEmpty);
    // Both original source photos still intact.
    for (final f in loaded.frames) {
      expect(await File(f.filePath).exists(), isTrue);
    }
  });

  group('EquirectangularValidator', () {
    const validator = EquirectangularValidator();

    test('validates seamless 2:1 full sphere vs non-2:1 vs seam-broken output', () async {
      // 1. Valid 2:1 full-coverage seamless world under multiRowSphere mode.
      final fullPath = p.join(tempRoot.path, 'full_eq.jpg');
      final fullCanvas = _buildSynthetic360World(width: 600, height: 300);
      await File(fullPath).writeAsBytes(img.encodeJpg(fullCanvas, quality: 95));

      final fullVal = await validator.validate(
        imagePath: fullPath,
        captureMode: CaptureMode.multiRowSphere,
      );
      expect(fullVal.isValidImage, isTrue);
      expect(fullVal.matchesTwoToOneRatio, isTrue);
      expect(fullVal.wraparoundContinuityPassed, isTrue);
      expect(fullVal.isCompleteSphere, isTrue);
      expect(fullVal.coverageClassification, CoverageClassification.completeSphere);

      // Same 2:1 file under horizontalRing360 mode MUST NOT claim completeSphere.
      final ringModeVal = await validator.validate(
        imagePath: fullPath,
        captureMode: CaptureMode.horizontalRing360,
      );
      expect(ringModeVal.isCompleteSphere, isFalse);

      // 2. Seam-broken 2:1 image (left edge bright red, right edge bright blue).
      final brokenSeam = img.Image(width: 400, height: 200);
      for (var y = 0; y < 200; y++) {
        for (var x = 0; x < 400; x++) {
          if (x < 200) {
            brokenSeam.setPixelRgb(x, y, 230, 30, 30);
          } else {
            brokenSeam.setPixelRgb(x, y, 20, 40, 230);
          }
        }
      }
      final brokenPath = p.join(tempRoot.path, 'broken_seam.jpg');
      await File(brokenPath).writeAsBytes(img.encodeJpg(brokenSeam, quality: 95));
      final brokenVal = await validator.validate(
        imagePath: brokenPath,
        captureMode: CaptureMode.multiRowSphere,
      );
      expect(brokenVal.wraparoundChecked, isTrue);
      expect(brokenVal.wraparoundContinuityPassed, isFalse);
      expect(brokenVal.isCompleteSphere, isFalse);

      // 3. Non-2:1 aspect ratio image is rejected as invalid equirectangular.
      final wrongRatio = img.Image(width: 400, height: 300);
      img.fill(wrongRatio, color: img.ColorRgb8(80, 120, 160));
      final wrongPath = p.join(tempRoot.path, 'wrong_ratio.jpg');
      await File(wrongPath).writeAsBytes(img.encodeJpg(wrongRatio, quality: 90));
      final wrongVal = await validator.validate(
        imagePath: wrongPath,
        captureMode: CaptureMode.multiRowSphere,
      );
      expect(wrongVal.matchesTwoToOneRatio, isFalse);
      expect(wrongVal.coverageClassification, CoverageClassification.invalid);
    });
  });
}
