import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/errors/app_failure.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/models/capture_profile.dart';
import '../../../core/models/panorama_models.dart';
import '../../../core/utils/file_naming_utils.dart';
import '../domain/storage_repository.dart';

/// Manages MAZPHERE local storage with strict separation between:
/// - `sessions/<sessionId>/raw/`      (immutable captured source photos)
/// - `panoramas/<panoramaId>/`        (completed equirectangular & cropped outputs)
/// - `temp_processing/<jobId>/`       (ephemeral scratch workspace, safe to purge)
class LocalStorageService implements StorageRepository {
  LocalStorageService({Directory? rootOverride}) : _rootOverride = rootOverride;

  final Directory? _rootOverride;
  Directory? _rootDir;

  Future<Directory> _ensureRoot() async {
    if (_rootDir != null) return _rootDir!;
    final base = _rootOverride ?? await getApplicationDocumentsDirectory();
    final root = Directory(p.join(base.path, AppConstants.rootStorageDir));
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    for (final sub in const [
      AppConstants.sessionsDir,
      AppConstants.panoramasDir,
      AppConstants.tempWorkDir,
    ]) {
      final dir = Directory(p.join(root.path, sub));
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
    }
    _rootDir = root;
    return root;
  }

  Directory _sessionsDir(Directory root) =>
      Directory(p.join(root.path, AppConstants.sessionsDir));

  Directory _panoramasDir(Directory root) =>
      Directory(p.join(root.path, AppConstants.panoramasDir));

  Directory _tempDir(Directory root) =>
      Directory(p.join(root.path, AppConstants.tempWorkDir));

  Directory _sessionDir(Directory root, String sessionId) =>
      Directory(p.join(_sessionsDir(root).path, sessionId));

  Directory _sessionRawDir(Directory root, String sessionId) => Directory(
        p.join(_sessionDir(root, sessionId).path, AppConstants.rawFramesSubdir),
      );

  File _sessionManifestFile(Directory root, String sessionId) => File(
        p.join(
          _sessionDir(root, sessionId).path,
          AppConstants.sessionManifestFilename,
        ),
      );

  @override
  Future<void> initialize() async {
    await _ensureRoot();
  }

  @override
  Future<CaptureSession> createSession(
    CaptureMode mode, {
    CaptureEnvironmentProfile profile = CaptureEnvironmentProfile.largeIndoor,
  }) async {
    final root = await _ensureRoot();
    final now = DateTime.now().toUtc();
    final sessionId = FileNamingUtils.generateSessionId(now);
    final rawDir = _sessionRawDir(root, sessionId);
    await rawDir.create(recursive: true);

    final session = CaptureSession(
      id: sessionId,
      mode: mode,
      profile: profile,
      createdAt: now,
      updatedAt: now,
      status: SessionStatus.capturing,
      frames: const [],
    );
    await _writeJsonAtomic(_sessionManifestFile(root, sessionId), session.toJson());
    return session;
  }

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
    double horizontalFovDeg = AppConstants.defaultHorizontalFovDeg,
    double verticalFovDeg = AppConstants.defaultVerticalFovDeg,
    String cameraOrientation = 'portrait',
    String fovSource = 'documented_fallback_54x68',
    bool exposureLocked = false,
    double? meanLuminance,
    Map<String, dynamic> exposureInfo = const <String, dynamic>{},
    double angularVelocityDegPerSec = 0.0,
  }) async {
    final root = await _ensureRoot();
    final session = await getSession(sessionId);
    if (session == null) {
      throw StorageFailure(
        code: 'SESSION_NOT_FOUND',
        message: 'Capture session $sessionId was not found.',
      );
    }
    if (!await temporaryCaptureFile.exists()) {
      throw StorageFailure(
        code: 'SOURCE_CAPTURE_MISSING',
        message: 'Temporary captured file does not exist.',
        technicalDetails: temporaryCaptureFile.path,
      );
    }

    final rawDir = _sessionRawDir(root, sessionId);
    if (!await rawDir.exists()) {
      await rawDir.create(recursive: true);
    }

    final ext = p.extension(temporaryCaptureFile.path).replaceFirst('.', '');
    final safeExt = ext.isEmpty ? 'jpg' : ext.toLowerCase();

    // Generate guaranteed unique destination path (never overwrite an existing original).
    File destFile;
    do {
      final filename = FileNamingUtils.generateFrameFilename(
        sequenceIndex: sequenceIndex,
        rowLabel: row.id,
        extension: safeExt,
      );
      destFile = File(p.join(rawDir.path, filename));
    } while (await destFile.exists());

    await temporaryCaptureFile.copy(destFile.path);
    final sizeBytes = await destFile.length();

    final frame = CapturedFrame(
      id: FileNamingUtils.generateFrameId(),
      sequenceIndex: sequenceIndex,
      filePath: destFile.path,
      capturedAt: DateTime.now().toUtc(),
      yawDeg: yawDeg,
      pitchDeg: pitchDeg,
      rollDeg: rollDeg,
      width: width,
      height: height,
      fileSizeBytes: sizeBytes,
      targetId: targetId,
      row: row,
      horizontalFovDeg: horizontalFovDeg,
      verticalFovDeg: verticalFovDeg,
      cameraOrientation: cameraOrientation,
      fovSource: fovSource,
      exposureLocked: exposureLocked,
      meanLuminance: meanLuminance,
      exposureInfo: exposureInfo,
      angularVelocityDegPerSec: angularVelocityDegPerSec,
    );

    final updatedFrames = [...session.frames, frame]
      ..sort((a, b) => a.sequenceIndex.compareTo(b.sequenceIndex));
    await updateSession(session.copyWith(frames: updatedFrames));
    return frame;
  }

  @override
  Future<CaptureSession> deleteSourceFrame({
    required String sessionId,
    required String frameId,
  }) async {
    final session = await getSession(sessionId);
    if (session == null) {
      throw StorageFailure(
        code: 'SESSION_NOT_FOUND',
        message: 'Capture session $sessionId was not found.',
      );
    }

    final targetIndex = session.frames.indexWhere((f) => f.id == frameId);
    if (targetIndex == -1) return session;

    final removed = session.frames[targetIndex];
    final file = File(removed.filePath);
    if (await file.exists()) {
      await file.delete();
    }

    final remaining = List<CapturedFrame>.from(session.frames)
      ..removeAt(targetIndex);
    return updateSession(session.copyWith(frames: remaining));
  }

  @override
  Future<CaptureSession?> getSession(String sessionId) async {
    final root = await _ensureRoot();
    final manifest = _sessionManifestFile(root, sessionId);
    if (!await manifest.exists()) return null;
    try {
      final content = await manifest.readAsString();
      final decoded = jsonDecode(content) as Map<String, dynamic>;
      return CaptureSession.fromJson(decoded);
    } catch (e) {
      throw StorageFailure(
        code: 'CORRUPT_SESSION_MANIFEST',
        message: 'Unable to parse session metadata for $sessionId.',
        technicalDetails: e.toString(),
      );
    }
  }

  @override
  Future<List<CaptureSession>> listSessions() async {
    final root = await _ensureRoot();
    final dir = _sessionsDir(root);
    if (!await dir.exists()) return const [];

    final sessions = <CaptureSession>[];
    await for (final entity in dir.list()) {
      if (entity is Directory) {
        final manifest = File(
          p.join(entity.path, AppConstants.sessionManifestFilename),
        );
        if (await manifest.exists()) {
          try {
            final content = await manifest.readAsString();
            sessions.add(
              CaptureSession.fromJson(
                jsonDecode(content) as Map<String, dynamic>,
              ),
            );
          } catch (_) {
            // Skip unreadable corrupt manifests without crashing listing.
          }
        }
      }
    }
    sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return sessions;
  }

  @override
  Future<CaptureSession> updateSession(CaptureSession session) async {
    final root = await _ensureRoot();
    final updated = session.copyWith(updatedAt: DateTime.now().toUtc());
    await _writeJsonAtomic(
      _sessionManifestFile(root, updated.id),
      updated.toJson(),
    );
    return updated;
  }

  @override
  Future<Directory> createTempWorkDir(String jobId) async {
    final root = await _ensureRoot();
    final dir = Directory(
      p.join(_tempDir(root).path, FileNamingUtils.sanitizeToken(jobId)),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  @override
  Future<void> clearTempWorkDir(String jobId) async {
    final root = await _ensureRoot();
    final dir = Directory(
      p.join(_tempDir(root).path, FileNamingUtils.sanitizeToken(jobId)),
    );
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  @override
  Future<
      ({
        String panoramaId,
        String equirectangularPath,
        String croppedPath,
        Directory panoramaDir,
      })> allocatePanoramaOutputPaths() async {
    final root = await _ensureRoot();
    String panoramaId;
    Directory panoDir;
    do {
      panoramaId = FileNamingUtils.generatePanoramaId();
      panoDir = Directory(p.join(_panoramasDir(root).path, panoramaId));
    } while (await panoDir.exists());

    await panoDir.create(recursive: true);

    final eqPath = p.join(
      panoDir.path,
      FileNamingUtils.generatePanoramaFilename(
        panoramaId: panoramaId,
        isEquirectangular: true,
      ),
    );
    final croppedPath = p.join(
      panoDir.path,
      FileNamingUtils.generatePanoramaFilename(
        panoramaId: panoramaId,
        isEquirectangular: false,
      ),
    );
    return (
      panoramaId: panoramaId,
      equirectangularPath: eqPath,
      croppedPath: croppedPath,
      panoramaDir: panoDir,
    );
  }

  @override
  Future<PanoramaMetadata> savePanoramaMetadata(
    PanoramaMetadata metadata,
  ) async {
    final root = await _ensureRoot();
    final panoDir = Directory(p.join(_panoramasDir(root).path, metadata.id));
    if (!await panoDir.exists()) {
      await panoDir.create(recursive: true);
    }
    final metaFile = File(
      p.join(panoDir.path, AppConstants.panoramaMetadataFilename),
    );
    await _writeJsonAtomic(metaFile, metadata.toJson());
    return metadata;
  }

  @override
  Future<List<PanoramaMetadata>> listPanoramas() async {
    final root = await _ensureRoot();
    final dir = _panoramasDir(root);
    if (!await dir.exists()) return const [];

    final panoramas = <PanoramaMetadata>[];
    await for (final entity in dir.list()) {
      if (entity is Directory) {
        final metaFile = File(
          p.join(entity.path, AppConstants.panoramaMetadataFilename),
        );
        if (await metaFile.exists()) {
          try {
            final decoded =
                jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
            panoramas.add(PanoramaMetadata.fromJson(decoded));
          } catch (_) {
            // Skip corrupted metadata without crashing gallery.
          }
        }
      }
    }
    panoramas.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return panoramas;
  }

  @override
  Future<PanoramaMetadata?> getPanorama(String panoramaId) async {
    final root = await _ensureRoot();
    final metaFile = File(
      p.join(
        _panoramasDir(root).path,
        panoramaId,
        AppConstants.panoramaMetadataFilename,
      ),
    );
    if (!await metaFile.exists()) return null;
    final decoded =
        jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
    return PanoramaMetadata.fromJson(decoded);
  }

  @override
  Future<void> deletePanorama(String panoramaId) async {
    final root = await _ensureRoot();
    final panoDir = Directory(p.join(_panoramasDir(root).path, panoramaId));
    if (await panoDir.exists()) {
      await panoDir.delete(recursive: true);
    }
  }

  @override
  Future<void> deleteSession(String sessionId) async {
    final root = await _ensureRoot();
    final dir = _sessionDir(root, sessionId);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  @override
  Future<List<CaptureSession>> recoverInterruptedSessions() async {
    final root = await _ensureRoot();
    final sessions = await listSessions();
    final recovered = <CaptureSession>[];

    for (final session in sessions) {
      if (session.status == SessionStatus.processing) {
        final updated = await updateSession(
          session.copyWith(
            status: SessionStatus.interrupted,
            lastError:
                'Processing was interrupted before completion. Source photographs remain intact and can be restitched.',
          ),
        );
        recovered.add(updated);
      }
    }

    // Purge any stale temporary processing folders while never touching raw/ or panoramas/.
    final tempRoot = _tempDir(root);
    if (await tempRoot.exists()) {
      await for (final entity in tempRoot.list()) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    }
    return recovered;
  }

  @override
  Future<StorageSummary> getStorageSummary() async {
    final root = await _ensureRoot();
    final sessions = await listSessions();
    final panoramas = await listPanoramas();
    final interruptedCount = sessions
        .where((s) => s.status == SessionStatus.interrupted)
        .length;

    return StorageSummary(
      sessionCount: sessions.length,
      panoramaCount: panoramas.length,
      interruptedSessionCount: interruptedCount,
      totalSourceBytes: await _computeDirectorySize(_sessionsDir(root)),
      totalPanoramaBytes: await _computeDirectorySize(_panoramasDir(root)),
      tempBytes: await _computeDirectorySize(_tempDir(root)),
    );
  }

  Future<int> _computeDirectorySize(Directory dir) async {
    if (!await dir.exists()) return 0;
    var total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } catch (_) {}
      }
    }
    return total;
  }

  /// Writes JSON via a temporary sibling file and atomic rename to avoid
  /// half-written manifests if the app is killed mid-write.
  Future<void> _writeJsonAtomic(File target, Map<String, dynamic> data) async {
    final parent = target.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final tmpFile = File('${target.path}.tmp');
    final encoder = const JsonEncoder.withIndent('  ');
    await tmpFile.writeAsString(encoder.convert(data), flush: true);
    if (await target.exists()) {
      await target.delete();
    }
    await tmpFile.rename(target.path);
  }
}
