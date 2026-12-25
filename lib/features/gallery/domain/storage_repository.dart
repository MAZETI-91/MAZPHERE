import 'dart:io';

import '../../../core/models/capture_models.dart';
import '../../../core/models/capture_profile.dart';
import '../../../core/models/panorama_models.dart';

/// Storage usage snapshot for local MAZPHERE media.
class StorageSummary {
  const StorageSummary({
    required this.sessionCount,
    required this.panoramaCount,
    required this.interruptedSessionCount,
    required this.totalSourceBytes,
    required this.totalPanoramaBytes,
    required this.tempBytes,
  });

  final int sessionCount;
  final int panoramaCount;
  final int interruptedSessionCount;
  final int totalSourceBytes;
  final int totalPanoramaBytes;
  final int tempBytes;

  int get totalBytes => totalSourceBytes + totalPanoramaBytes + tempBytes;
}

/// Abstract local storage contract so gallery/capture/processing remain testable.
abstract class StorageRepository {
  Future<void> initialize();

  Future<CaptureSession> createSession(
    CaptureMode mode, {
    CaptureEnvironmentProfile profile = CaptureEnvironmentProfile.largeIndoor,
  });

  /// Copies a temporary camera capture into immutable session raw storage.
  /// Never overwrites existing original frames.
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
  });

  /// Removes a captured frame when the user explicitly requests deletion/recapture.
  Future<CaptureSession> deleteSourceFrame({
    required String sessionId,
    required String frameId,
  });

  Future<CaptureSession?> getSession(String sessionId);

  Future<List<CaptureSession>> listSessions();

  Future<CaptureSession> updateSession(CaptureSession session);

  /// Creates an isolated temporary working directory for a stitching job.
  Future<Directory> createTempWorkDir(String jobId);

  /// Cleans up temporary working files without touching raw frames or panoramas.
  Future<void> clearTempWorkDir(String jobId);

  /// Allocates unique output paths inside the dedicated completed panoramas folder.
  Future<({String panoramaId, String equirectangularPath, String croppedPath, Directory panoramaDir})>
      allocatePanoramaOutputPaths();

  Future<PanoramaMetadata> savePanoramaMetadata(PanoramaMetadata metadata);

  Future<List<PanoramaMetadata>> listPanoramas();

  Future<PanoramaMetadata?> getPanorama(String panoramaId);

  Future<void> deletePanorama(String panoramaId);

  Future<void> deleteSession(String sessionId);

  /// Detects any sessions stuck in [SessionStatus.processing] from a prior crash
  /// or force-close, marks them [SessionStatus.interrupted], and cleans orphaned temp work.
  Future<List<CaptureSession>> recoverInterruptedSessions();

  Future<StorageSummary> getStorageSummary();
}
