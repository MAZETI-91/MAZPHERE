import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mazphere/core/errors/app_failure.dart';
import 'package:mazphere/core/models/camera_calibration.dart';
import 'package:mazphere/features/camera/domain/camera_repository.dart';
import 'package:mazphere/features/camera/presentation/camera_view_model.dart';
import 'package:mazphere/features/gallery/data/local_storage_service.dart';
import 'package:path/path.dart' as p;

class _FakePermissionGateway implements CameraPermissionGateway {
  _FakePermissionGateway({
    this.initialState = CameraPermissionState.denied,
    this.afterRequestState = CameraPermissionState.granted,
  });

  CameraPermissionState initialState;
  CameraPermissionState afterRequestState;
  bool openedSettings = false;

  @override
  Future<CameraPermissionState> checkCameraPermission() async => initialState;

  @override
  Future<CameraPermissionState> requestCameraPermission() async {
    initialState = afterRequestState;
    return afterRequestState;
  }

  @override
  Future<bool> openSystemAppSettings() async {
    openedSettings = true;
    return true;
  }
}

class _FakeCameraGateway implements CameraGateway {
  _FakeCameraGateway({required this.tempDir, this.failInitWith});

  final Directory tempDir;
  AppFailure? failInitWith;
  bool _initialized = false;
  bool _exposureLocked = false;
  int _captureCounter = 0;

  @override
  bool get isInitialized => _initialized;

  @override
  CameraController? get controller => null;

  @override
  bool get isExposureLocked => _exposureLocked;

  @override
  double get previewAspectRatio => 3 / 4;

  @override
  CameraCalibrationInfo get calibration => CameraCalibrationInfo.fallback();

  @override
  Future<void> initialize({
    ResolutionPreset preset = ResolutionPreset.high,
    bool preferBackCamera = true,
  }) async {
    if (failInitWith != null) throw failInitWith!;
    _initialized = true;
  }

  @override
  Future<CameraCaptureResult> capturePhoto() async {
    if (!_initialized) {
      throw const CameraFailure(
        code: 'CAMERA_NOT_INITIALIZED',
        message: 'Camera not initialized.',
      );
    }
    _captureCounter++;
    final sample = img.Image(width: 240, height: 180);
    img.fill(sample, color: img.ColorRgb8(20 + _captureCounter * 25, 90, 160));
    final file = File(p.join(tempDir.path, 'tmp_cap_$_captureCounter.jpg'));
    await file.writeAsBytes(img.encodeJpg(sample, quality: 90));
    return CameraCaptureResult(
      tempFile: file,
      width: 240,
      height: 180,
      capturedAt: DateTime.now().toUtc(),
      estimatedHorizontalFovDeg: 62.0,
      estimatedVerticalFovDeg: 48.0,
    );
  }

  @override
  Future<void> setExposureAndFocusLock(bool locked) async {
    _exposureLocked = locked;
  }

  @override
  Future<void> dispose() async {
    _initialized = false;
  }
}

void main() {
  late Directory tempRoot;
  late LocalStorageService storage;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('mazphere_cam_test_');
    storage = LocalStorageService(rootOverride: tempRoot);
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test('Camera initializes after permission grant, captures, deletes, and recaptures', () async {
    final perm = _FakePermissionGateway(
      initialState: CameraPermissionState.denied,
      afterRequestState: CameraPermissionState.granted,
    );
    final cam = _FakeCameraGateway(tempDir: tempRoot);
    final vm = CameraViewModel(
      permissionGateway: perm,
      cameraGateway: cam,
      storageRepository: storage,
    );

    await vm.initialize();
    expect(vm.permissionState, CameraPermissionState.granted);
    expect(vm.hardwareState, CameraHardwareState.ready);
    expect(vm.failure, isNull);
    expect(vm.session, isNotNull);

    final f1 = await vm.captureSingleFrame();
    expect(f1, isNotNull);
    expect(vm.capturedFrames.length, 1);
    expect(await File(f1!.filePath).exists(), isTrue);

    await vm.toggleExposureLock();
    expect(vm.isExposureLocked, isTrue);

    final f2 = await vm.recaptureFrame(f1.id);
    expect(f2, isNotNull);
    expect(vm.capturedFrames.length, 1);
    expect(await File(f1.filePath).exists(), isFalse);
    expect(await File(f2!.filePath).exists(), isTrue);

    vm.dispose();
  });

  test('Permission denial and permanent denial produce typed PermissionFailure', () async {
    final perm = _FakePermissionGateway(
      initialState: CameraPermissionState.denied,
      afterRequestState: CameraPermissionState.permanentlyDenied,
    );
    final cam = _FakeCameraGateway(tempDir: tempRoot);
    final vm = CameraViewModel(
      permissionGateway: perm,
      cameraGateway: cam,
      storageRepository: storage,
    );

    await vm.initialize();
    expect(vm.hardwareState, CameraHardwareState.permissionDenied);
    expect(vm.failure, isA<PermissionFailure>());
    expect((vm.failure! as PermissionFailure).isPermanentlyDenied, isTrue);

    await vm.openSettings();
    expect(perm.openedSettings, isTrue);
    vm.dispose();
  });

  test('Camera hardware error is surfaced cleanly and recovers on retry', () async {
    final perm = _FakePermissionGateway(
      initialState: CameraPermissionState.granted,
      afterRequestState: CameraPermissionState.granted,
    );
    final cam = _FakeCameraGateway(
      tempDir: tempRoot,
      failInitWith: const CameraFailure(
        code: 'NO_CAMERA_AVAILABLE',
        message: 'No camera hardware found.',
      ),
    );
    final vm = CameraViewModel(
      permissionGateway: perm,
      cameraGateway: cam,
      storageRepository: storage,
    );

    await vm.initialize();
    expect(vm.hardwareState, CameraHardwareState.error);
    expect(vm.failure, isA<CameraFailure>());
    expect(vm.failure!.code, 'NO_CAMERA_AVAILABLE');

    // Simulate camera becoming available on retry.
    cam.failInitWith = null;
    await vm.initialize();
    expect(vm.hardwareState, CameraHardwareState.ready);
    expect(vm.failure, isNull);
    vm.dispose();
  });
}
