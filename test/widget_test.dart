import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mazphere/app.dart';
import 'package:mazphere/core/di/mazphere_dependencies.dart';
import 'package:mazphere/core/models/camera_calibration.dart';
import 'package:mazphere/core/models/capture_models.dart';
import 'package:mazphere/core/models/capture_profile.dart';
import 'package:mazphere/core/models/panorama_models.dart';
import 'package:mazphere/features/camera/domain/camera_repository.dart';
import 'package:mazphere/features/gallery/domain/storage_repository.dart';
import 'package:mazphere/features/gallery/presentation/panorama_result_screen.dart';
import 'package:mazphere/features/panorama_capture/data/orientation_sensor_service.dart';
import 'package:mazphere/features/panorama_capture/presentation/panorama_capture_screen.dart';
import 'package:mazphere/features/panorama_processing/data/dart_spherical_stitching_engine.dart';
import 'package:mazphere/features/panorama_processing/data/stitching_coordinator.dart';
import 'package:path/path.dart' as p;

class _NoOpPerm implements CameraPermissionGateway {
  @override
  Future<CameraPermissionState> checkCameraPermission() async =>
      CameraPermissionState.denied;
  @override
  Future<CameraPermissionState> requestCameraPermission() async =>
      CameraPermissionState.denied;
  @override
  Future<bool> openSystemAppSettings() async => true;
}

class _NoOpCamera implements CameraGateway {
  @override
  bool get isInitialized => false;
  @override
  CameraController? get controller => null;
  @override
  bool get isExposureLocked => false;
  @override
  double get previewAspectRatio => 3 / 4;
  @override
  CameraCalibrationInfo get calibration => CameraCalibrationInfo.fallback();
  @override
  Future<void> initialize({
    ResolutionPreset preset = ResolutionPreset.high,
    bool preferBackCamera = true,
  }) async {}
  @override
  Future<CameraCaptureResult> capturePhoto() => throw UnimplementedError();
  @override
  Future<void> setExposureAndFocusLock(bool locked) async {}
  @override
  Future<void> dispose() async {}
}

class _NoOpOrientation implements OrientationSensorGateway {
  @override
  Stream<DeviceOrientationReading> get orientationStream =>
      const Stream.empty();
  @override
  DeviceOrientationReading get latestReading => DeviceOrientationReading.zero();
  @override
  Future<void> start() async {}
  @override
  void recenterYaw() {}
  @override
  Future<void> stop() async {}
}

class _InMemoryStorage implements StorageRepository {
  _InMemoryStorage({
    this.sessions = const [],
    this.panoramas = const [],
  });

  final List<CaptureSession> sessions;
  final List<PanoramaMetadata> panoramas;

  @override
  Future<void> initialize() async {}

  @override
  Future<List<CaptureSession>> recoverInterruptedSessions() async => const [];

  @override
  Future<List<CaptureSession>> listSessions() async => sessions;

  @override
  Future<List<PanoramaMetadata>> listPanoramas() async => panoramas;

  @override
  Future<CaptureSession?> getSession(String sessionId) async =>
      sessions.where((s) => s.id == sessionId).firstOrNull;

  @override
  Future<PanoramaMetadata?> getPanorama(String panoramaId) async =>
      panoramas.where((p) => p.id == panoramaId).firstOrNull;

  @override
  Future<StorageSummary> getStorageSummary() async => StorageSummary(
        sessionCount: sessions.length,
        panoramaCount: panoramas.length,
        interruptedSessionCount: sessions
            .where((s) => s.status == SessionStatus.interrupted)
            .length,
        totalSourceBytes: 0,
        totalPanoramaBytes: 0,
        tempBytes: 0,
      );

  @override
  Future<CaptureSession> createSession(
    CaptureMode mode, {
    CaptureEnvironmentProfile profile = CaptureEnvironmentProfile.largeIndoor,
  }) async =>
      CaptureSession(
        id: 'mem_sess_1',
        mode: mode,
        profile: profile,
        createdAt: DateTime.now().toUtc(),
        updatedAt: DateTime.now().toUtc(),
        status: SessionStatus.capturing,
        frames: const [],
      );

  @override
  Future<CapturedFrame> saveSourceFrame({
    required String sessionId,
    required File temporaryCaptureFile,
    required int sequenceIndex,
    required double yawDeg,
    required double pitchDeg,
    required double rollDeg,
    required int width,
    required int height,
    String? targetId,
    CaptureRow row = CaptureRow.equator,
    double horizontalFovDeg = 54.0,
    double verticalFovDeg = 68.0,
    String cameraOrientation = 'portrait',
    String fovSource = 'documented_fallback_54x68',
    bool exposureLocked = false,
    double? meanLuminance,
    Map<String, dynamic> exposureInfo = const <String, dynamic>{},
    double angularVelocityDegPerSec = 0.0,
  }) =>
      throw UnimplementedError();

  @override
  Future<CaptureSession> deleteSourceFrame({
    required String sessionId,
    required String frameId,
  }) =>
      throw UnimplementedError();

  @override
  Future<CaptureSession> updateSession(CaptureSession session) async => session;

  @override
  Future<Directory> createTempWorkDir(String jobId) =>
      throw UnimplementedError();

  @override
  Future<void> clearTempWorkDir(String jobId) async {}

  @override
  Future<
      ({
        String panoramaId,
        String equirectangularPath,
        String croppedPath,
        Directory panoramaDir,
      })> allocatePanoramaOutputPaths() => throw UnimplementedError();

  @override
  Future<PanoramaMetadata> savePanoramaMetadata(PanoramaMetadata metadata) async =>
      metadata;

  @override
  Future<void> deletePanorama(String panoramaId) async {}

  @override
  Future<void> deleteSession(String sessionId) async {}
}

void main() {
  testWidgets('MAZPHERE HomeScreen renders brand identity and primary camera actions', (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = _InMemoryStorage();
    final deps = MazphereDependencies(
      storageRepository: storage,
      permissionGateway: _NoOpPerm(),
      cameraGatewayFactory: _NoOpCamera.new,
      orientationGatewayFactory: _NoOpOrientation.new,
      stitchingCoordinator: StitchingCoordinator(
        storageRepository: storage,
        primaryEngine: const DartSphericalStitchingEngine(),
      ),
    );

    await tester.pumpWidget(MazphereApp(dependencies: deps));
    await tester.pumpAndSettle();

    expect(find.text('MAZPHERE'), findsOneWidget);
    expect(find.text('Start Guided 360° Capture'), findsOneWidget);
    expect(find.text('Multi-Row Sphere'), findsOneWidget);
    expect(find.text('Camera Screen'), findsOneWidget);
    expect(find.text('No Panoramas Yet'), findsOneWidget);
  });

  testWidgets('PanoramaResultScreen displays honest 2:1 validation telemetry', (tester) async {
    tester.view.physicalSize = const Size(430, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tmp = Directory.systemTemp.createTempSync('mazphere_res_ui_');
    addTearDown(() {
      try {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    final eqPath = p.join(tmp.path, 'sample_eq.jpg');
    final sample = img.Image(width: 400, height: 200);
    img.fill(sample, color: img.ColorRgb8(20, 80, 140));
    final eqBytes = img.encodeJpg(sample, quality: 90);
    File(eqPath).writeAsBytesSync(eqBytes);

    final storage = _InMemoryStorage();
    final deps = MazphereDependencies(
      storageRepository: storage,
      permissionGateway: _NoOpPerm(),
      cameraGatewayFactory: _NoOpCamera.new,
      orientationGatewayFactory: _NoOpOrientation.new,
      stitchingCoordinator: StitchingCoordinator(
        storageRepository: storage,
        primaryEngine: const DartSphericalStitchingEngine(),
      ),
    );

    final meta = PanoramaMetadata(
      id: 'pano_test_1',
      sessionId: 'sess_test_1',
      createdAt: DateTime.now().toUtc(),
      status: StitchingStatus.partial,
      engineUsed: 'android_opencv_4.12_spherical_v1',
      captureMode: CaptureMode.horizontalRing360,
      equirectangularPath: eqPath,
      sourceFrameCount: 12,
      alignedFrameCount: 11,
      failedFrameIndices: const [7],
      width: 400,
      height: 200,
      fileSizeBytes: eqBytes.length,
      processingDurationMs: 2450,
      estimatedFocalLengthPx: 380.0,
      validation: const EquirectangularValidation(
        isValidImage: true,
        width: 400,
        height: 200,
        aspectRatio: 2.0,
        matchesTwoToOneRatio: true,
        horizontalCoverageDeg: 356.0,
        verticalCoverageDeg: 68.0,
        missingAreaRatio: 0.62,
        wraparoundChecked: true,
        wraparoundContinuityPassed: true,
        wraparoundMeanEdgeDiff: 8.4,
        isCompleteSphere: false,
        coverageClassification: CoverageClassification.horizontal360Only,
        notes: [
          'Zenith and nadir polar caps remain uncovered.',
          'Horizontal wraparound continuity verified.',
        ],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: PanoramaResultScreen(dependencies: deps, metadata: meta),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('PANORAMA RESULT'), findsOneWidget);
    expect(find.text('PARTIAL PANORAMA'), findsOneWidget);
    expect(find.text('2:1 Ratio Valid'), findsOneWidget);
    expect(find.text('400×200 (2.00:1)'), findsOneWidget);
    expect(find.text('11 / 12'), findsOneWidget);
  });

  testWidgets('HomeScreen displays recoverable interrupted sessions and saved panoramas without overflow', (tester) async {
    tester.view.physicalSize = const Size(430, 1150);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final interrupted = CaptureSession(
      id: 'sess_int_1',
      mode: CaptureMode.horizontalRing360,
      createdAt: DateTime.now().toUtc(),
      updatedAt: DateTime.now().toUtc(),
      status: SessionStatus.interrupted,
      lastError: 'Interrupted before completion; originals intact.',
      frames: List.generate(
        2,
        (i) => CapturedFrame(
          id: 'f_$i',
          sequenceIndex: i + 1,
          filePath: '/nonexistent_$i.jpg',
          capturedAt: DateTime.now().toUtc(),
          yawDeg: i * 30.0,
          pitchDeg: 0,
          rollDeg: 0,
          width: 320,
          height: 240,
          fileSizeBytes: 1000,
        ),
      ),
    );

    final savedMeta = PanoramaMetadata(
      id: 'pano_home_1',
      sessionId: 'sess_done_1',
      createdAt: DateTime.now().toUtc(),
      status: StitchingStatus.success,
      engineUsed: 'android_opencv_4.12_spherical_v1',
      captureMode: CaptureMode.horizontalRing360,
      equirectangularPath: '/nonexistent_eq.jpg',
      sourceFrameCount: 12,
      alignedFrameCount: 12,
      failedFrameIndices: const [],
      width: 2048,
      height: 1024,
      fileSizeBytes: 120000,
      processingDurationMs: 1800,
      estimatedFocalLengthPx: 500,
      validation: const EquirectangularValidation(
        isValidImage: true,
        width: 2048,
        height: 1024,
        aspectRatio: 2.0,
        matchesTwoToOneRatio: true,
        horizontalCoverageDeg: 360.0,
        verticalCoverageDeg: 62.0,
        missingAreaRatio: 0.65,
        wraparoundChecked: true,
        wraparoundContinuityPassed: true,
        wraparoundMeanEdgeDiff: 7.5,
        isCompleteSphere: false,
        coverageClassification: CoverageClassification.horizontal360Only,
        notes: ['Horizontal ring verified.'],
      ),
    );

    final storage = _InMemoryStorage(
      sessions: [interrupted],
      panoramas: [savedMeta],
    );
    final deps = MazphereDependencies(
      storageRepository: storage,
      permissionGateway: _NoOpPerm(),
      cameraGatewayFactory: _NoOpCamera.new,
      orientationGatewayFactory: _NoOpOrientation.new,
      stitchingCoordinator: StitchingCoordinator(
        storageRepository: storage,
        primaryEngine: const DartSphericalStitchingEngine(),
      ),
    );

    await tester.pumpWidget(MazphereApp(dependencies: deps));
    await tester.pumpAndSettle();

    expect(find.text('RECOVERABLE CAPTURE SESSIONS'), findsOneWidget);
    expect(find.text('1 saved'), findsOneWidget);
  });

  testWidgets('PanoramaCaptureScreen renders progressive spherical preview, profile pill, and indoor parallax banner without overflow', (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = _InMemoryStorage();
    final deps = MazphereDependencies(
      storageRepository: storage,
      permissionGateway: _GrantedUiPerm(),
      cameraGatewayFactory: _ReadyUiCamera.new,
      orientationGatewayFactory: _NoOpOrientation.new,
      stitchingCoordinator: StitchingCoordinator(
        storageRepository: storage,
        primaryEngine: const DartSphericalStitchingEngine(),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: PanoramaCaptureScreen(
          dependencies: deps,
          initialMode: CaptureMode.horizontalRing360,
          initialProfile: CaptureEnvironmentProfile.smallIndoor,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Small Indoor (20°)'), findsOneWidget);
    expect(find.text('360° Ring'), findsOneWidget);
    expect(find.textContaining('pivot around camera lens'), findsOneWidget);
    expect(find.text('0 / 18 captured · ~63% overlap'), findsOneWidget);
    expect(find.text('Targets / Retake'), findsOneWidget);
  });
}

class _GrantedUiPerm implements CameraPermissionGateway {
  @override
  Future<CameraPermissionState> checkCameraPermission() async =>
      CameraPermissionState.granted;
  @override
  Future<CameraPermissionState> requestCameraPermission() async =>
      CameraPermissionState.granted;
  @override
  Future<bool> openSystemAppSettings() async => true;
}

class _ReadyUiCamera extends _NoOpCamera {
  bool _ready = false;
  @override
  bool get isInitialized => _ready;
  @override
  Future<void> initialize({
    ResolutionPreset preset = ResolutionPreset.high,
    bool preferBackCamera = true,
  }) async {
    _ready = true;
  }
}
