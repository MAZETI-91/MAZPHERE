import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mazphere/core/models/capture_models.dart';
import 'package:mazphere/core/models/panorama_models.dart';
import 'package:mazphere/core/utils/image_validation_utils.dart';
import 'package:mazphere/features/gallery/data/local_storage_service.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempRoot;
  late LocalStorageService storage;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('mazphere_storage_test_');
    storage = LocalStorageService(rootOverride: tempRoot);
    await storage.initialize();
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  group('ImageValidationUtils', () {
    test('accepts valid JPEG and PNG images with exact dimensions', () async {
      final canvas = img.Image(width: 320, height: 240);
      img.fill(canvas, color: img.ColorRgb8(12, 85, 190));

      final jpgFile = File(p.join(tempRoot.path, 'valid.jpg'));
      await jpgFile.writeAsBytes(img.encodeJpg(canvas, quality: 90));
      final jpgRes = await ImageValidationUtils.validateImageFile(jpgFile.path);
      expect(jpgRes.isValid, isTrue);
      expect(jpgRes.format, 'jpeg');
      expect(jpgRes.width, 320);
      expect(jpgRes.height, 240);

      final pngFile = File(p.join(tempRoot.path, 'valid.png'));
      await pngFile.writeAsBytes(img.encodePng(canvas));
      final pngRes = await ImageValidationUtils.validateImageFile(pngFile.path);
      expect(pngRes.isValid, isTrue);
      expect(pngRes.format, 'png');
    });

    test('rejects missing, empty, corrupted, and undersized images', () async {
      final missing = await ImageValidationUtils.validateImageFile(
        p.join(tempRoot.path, 'nope.jpg'),
      );
      expect(missing.isValid, isFalse);

      final emptyFile = File(p.join(tempRoot.path, 'empty.jpg'))
        ..writeAsBytesSync(const []);
      final emptyRes =
          await ImageValidationUtils.validateImageFile(emptyFile.path);
      expect(emptyRes.isValid, isFalse);

      final corruptFile = File(p.join(tempRoot.path, 'corrupt.jpg'))
        ..writeAsBytesSync([0x00, 0x11, 0x22, 0x33, 0x44, 0x55]);
      final corruptRes =
          await ImageValidationUtils.validateImageFile(corruptFile.path);
      expect(corruptRes.isValid, isFalse);

      final tiny = img.Image(width: 64, height: 64);
      final tinyFile = File(p.join(tempRoot.path, 'tiny.jpg'))
        ..writeAsBytesSync(img.encodeJpg(tiny));
      final tinyRes =
          await ImageValidationUtils.validateImageFile(tinyFile.path);
      expect(tinyRes.isValid, isFalse);
      expect(tinyRes.errorReason, contains('below minimum'));
    });
  });

  group('LocalStorageService', () {
    test('separates raw frames, panoramas, and temp work; never overwrites originals', () async {
      final session = await storage.createSession(CaptureMode.horizontalRing360);

      final srcCanvas = img.Image(width: 256, height: 192);
      img.fill(srcCanvas, color: img.ColorRgb8(80, 140, 210));
      final tmpPhoto = File(p.join(tempRoot.path, 'camera_tmp.jpg'));
      final originalBytes = img.encodeJpg(srcCanvas, quality: 92);
      await tmpPhoto.writeAsBytes(originalBytes);

      final frame1 = await storage.saveSourceFrame(
        sessionId: session.id,
        temporaryCaptureFile: tmpPhoto,
        sequenceIndex: 1,
        yawDeg: 0,
        pitchDeg: 0,
        rollDeg: 0,
        width: 256,
        height: 192,
      );
      final frame2 = await storage.saveSourceFrame(
        sessionId: session.id,
        temporaryCaptureFile: tmpPhoto,
        sequenceIndex: 1, // Even same sequence index must NEVER overwrite frame1
        yawDeg: 30,
        pitchDeg: 0,
        rollDeg: 0,
        width: 256,
        height: 192,
      );

      expect(frame1.filePath, isNot(equals(frame2.filePath)));
      expect(frame1.filePath, contains('sessions'));
      expect(frame1.filePath, contains('raw'));
      expect(await File(frame1.filePath).readAsBytes(), equals(originalBytes));
      expect(await File(frame2.filePath).readAsBytes(), equals(originalBytes));

      // Create temp work and clean it; raw frames must remain untouched.
      final workDir = await storage.createTempWorkDir('job_1');
      final scratch = File(p.join(workDir.path, 'scratch.tmp'))
        ..writeAsStringSync('intermediate');
      expect(await scratch.exists(), isTrue);
      await storage.clearTempWorkDir('job_1');
      expect(await workDir.exists(), isFalse);
      expect(await File(frame1.filePath).exists(), isTrue);

      // Allocate panorama output path in dedicated panoramas folder.
      final allocated = await storage.allocatePanoramaOutputPaths();
      expect(allocated.equirectangularPath, contains('panoramas'));
      expect(allocated.equirectangularPath, isNot(contains('sessions')));

      final eqImg = img.Image(width: 512, height: 256);
      await File(allocated.equirectangularPath).writeAsBytes(img.encodeJpg(eqImg));

      final meta = PanoramaMetadata(
        id: allocated.panoramaId,
        sessionId: session.id,
        createdAt: DateTime.now().toUtc(),
        status: StitchingStatus.partial,
        engineUsed: 'test_engine',
        captureMode: CaptureMode.horizontalRing360,
        equirectangularPath: allocated.equirectangularPath,
        sourceFrameCount: 2,
        alignedFrameCount: 2,
        failedFrameIndices: const [],
        width: 512,
        height: 256,
        fileSizeBytes: await File(allocated.equirectangularPath).length(),
        processingDurationMs: 120,
        estimatedFocalLengthPx: 250,
        validation: const EquirectangularValidation(
          isValidImage: true,
          width: 512,
          height: 256,
          aspectRatio: 2.0,
          matchesTwoToOneRatio: true,
          horizontalCoverageDeg: 90,
          verticalCoverageDeg: 60,
          missingAreaRatio: 0.75,
          wraparoundChecked: false,
          wraparoundContinuityPassed: false,
          wraparoundMeanEdgeDiff: 255,
          isCompleteSphere: false,
          coverageClassification: CoverageClassification.partialPanorama,
          notes: ['Test partial coverage'],
        ),
      );
      await storage.savePanoramaMetadata(meta);

      final listed = await storage.listPanoramas();
      expect(listed.length, 1);
      expect(listed.first.id, allocated.panoramaId);

      // Deleting panorama must NOT delete session raw frames.
      await storage.deletePanorama(allocated.panoramaId);
      expect((await storage.listPanoramas()), isEmpty);
      expect(await File(frame1.filePath).exists(), isTrue);
    });

    test('recovers interrupted processing sessions safely and cleans orphaned temp files', () async {
      final session = await storage.createSession(CaptureMode.multiRowSphere);
      final srcCanvas = img.Image(width: 200, height: 150);
      final tmpPhoto = File(p.join(tempRoot.path, 'orig.jpg'))
        ..writeAsBytesSync(img.encodeJpg(srcCanvas));

      final saved = await storage.saveSourceFrame(
        sessionId: session.id,
        temporaryCaptureFile: tmpPhoto,
        sequenceIndex: 1,
        yawDeg: 0,
        pitchDeg: 0,
        rollDeg: 0,
        width: 200,
        height: 150,
      );

      // Simulate app crash mid-processing with leftover temp folder.
      await storage.updateSession(
        (await storage.getSession(session.id))!
            .copyWith(status: SessionStatus.processing),
      );
      final orphaned = await storage.createTempWorkDir('crashed_job');
      File(p.join(orphaned.path, 'partial.bin')).writeAsBytesSync([1, 2, 3]);

      final recovered = await storage.recoverInterruptedSessions();
      expect(recovered.length, 1);
      expect(recovered.first.status, SessionStatus.interrupted);
      expect(await orphaned.exists(), isFalse);
      expect(await File(saved.filePath).exists(), isTrue);
    });
  });
}
