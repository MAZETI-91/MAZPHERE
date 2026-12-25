import 'package:flutter/foundation.dart';

import '../../../core/models/capture_models.dart';
import '../../../core/models/panorama_models.dart';
import '../data/stitching_coordinator.dart';
import '../domain/stitching_models.dart';

/// Drives the Processing Screen with live stage progress and failure diagnostics.
class ProcessingController extends ChangeNotifier {
  ProcessingController({
    required StitchingCoordinator coordinator,
    required CaptureSession session,
  })  : _coordinator = coordinator,
        _session = session;

  final StitchingCoordinator _coordinator;
  final CaptureSession _session;

  StitchingProgress _progress = const StitchingProgress(
    stage: StitchingStage.initializing,
    progress: 0.0,
    message: 'Preparing stitching pipeline...',
  );
  StitchingJobResult? _result;
  bool _isRunning = false;
  bool _disposed = false;

  CaptureSession get session => _session;
  StitchingProgress get progress => _progress;
  StitchingJobResult? get result => _result;
  bool get isRunning => _isRunning;

  Future<StitchingJobResult> startProcessing() async {
    if (_isRunning) {
      return _result ??
          const StitchingJobResult(status: StitchingStatus.failed);
    }
    _isRunning = true;
    _result = null;
    _progress = const StitchingProgress(
      stage: StitchingStage.initializing,
      progress: 0.02,
      message: 'Starting panorama stitching...',
    );
    _safeNotify();

    final outcome = await _coordinator.processSession(
      _session,
      onProgress: (p) {
        _progress = p;
        _safeNotify();
      },
    );

    _result = outcome;
    _isRunning = false;
    if (!outcome.hasOutput) {
      _progress = StitchingProgress(
        stage: StitchingStage.failed,
        progress: _progress.progress,
        message: outcome.failure?.message ?? 'Stitching failed.',
      );
    }
    _safeNotify();
    return outcome;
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
