import 'package:flutter/foundation.dart';

import '../../../core/models/capture_models.dart';
import '../../../core/models/panorama_models.dart';
import '../domain/storage_repository.dart';

/// Drives the Home Screen: recent panoramas, crash-recovered interrupted sessions,
/// unstitched sessions, and local storage telemetry.
class HomeController extends ChangeNotifier {
  HomeController({required StorageRepository storageRepository})
      : _storage = storageRepository;

  final StorageRepository _storage;

  bool _isLoading = false;
  List<PanoramaMetadata> _panoramas = const [];
  List<CaptureSession> _recoverableSessions = const [];
  StorageSummary? _storageSummary;
  String? _errorMessage;
  bool _disposed = false;

  bool get isLoading => _isLoading;
  List<PanoramaMetadata> get panoramas => _panoramas;
  List<CaptureSession> get recoverableSessions => _recoverableSessions;
  StorageSummary? get storageSummary => _storageSummary;
  String? get errorMessage => _errorMessage;

  Future<void> loadDashboard({bool runRecovery = false}) async {
    _isLoading = true;
    _errorMessage = null;
    _safeNotify();

    try {
      await _storage.initialize();
      if (runRecovery) {
        await _storage.recoverInterruptedSessions();
      }
      final panoramas = await _storage.listPanoramas();
      final sessions = await _storage.listSessions();
      final summary = await _storage.getStorageSummary();

      _panoramas = panoramas;
      _recoverableSessions = sessions
          .where(
            (s) =>
                s.frames.length >= 2 &&
                (s.status == SessionStatus.interrupted ||
                    s.status == SessionStatus.readyForProcessing ||
                    s.status == SessionStatus.failed),
          )
          .toList();
      _storageSummary = summary;
    } catch (e) {
      _errorMessage = 'Failed to load local MAZPHERE library: $e';
    } finally {
      _isLoading = false;
      _safeNotify();
    }
  }

  Future<void> deletePanorama(String panoramaId) async {
    await _storage.deletePanorama(panoramaId);
    await loadDashboard();
  }

  Future<void> deleteSession(String sessionId) async {
    await _storage.deleteSession(sessionId);
    await loadDashboard();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
