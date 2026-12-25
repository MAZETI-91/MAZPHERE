import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../../../core/di/mazphere_dependencies.dart';
import '../../../core/errors/app_failure.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/theme/mazphere_theme.dart';
import '../../../shared/widgets/mazphere_widgets.dart';
import '../../panorama_processing/presentation/processing_screen.dart';
import '../domain/camera_repository.dart';
import 'camera_view_model.dart';

/// Standalone Camera Screen supporting permission flow, live preview,
/// individual captures, exposure lock, frame deletion, and recapture.
class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key, required this.dependencies});

  final MazphereDependencies dependencies;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> {
  late final CameraViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = CameraViewModel(
      permissionGateway: widget.dependencies.permissionGateway,
      cameraGateway: widget.dependencies.cameraGatewayFactory(),
      storageRepository: widget.dependencies.storageRepository,
    );
    _viewModel.initialize();
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _sendToStitcher() async {
    final session = _viewModel.session;
    if (session == null || session.frames.length < 2) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ProcessingScreen(
          dependencies: widget.dependencies,
          session: session,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: MazphereColors.deepNavy,
      appBar: AppBar(
        backgroundColor: MazphereColors.deepNavy,
        title: const Text('CAMERA'),
        actions: [
          AnimatedBuilder(
            animation: _viewModel,
            builder: (context, _) {
              if (_viewModel.hardwareState != CameraHardwareState.ready) {
                return const SizedBox.shrink();
              }
              return IconButton(
                tooltip: _viewModel.isExposureLocked
                    ? 'Unlock Exposure/Focus'
                    : 'Lock Exposure/Focus',
                onPressed: _viewModel.toggleExposureLock,
                icon: Icon(
                  _viewModel.isExposureLocked
                      ? Icons.lock
                      : Icons.lock_open_outlined,
                  color: _viewModel.isExposureLocked
                      ? MazphereColors.electricCyan
                      : MazphereColors.textSecondary,
                ),
              );
            },
          ),
        ],
      ),
      body: AnimatedBuilder(
        animation: _viewModel,
        builder: (context, _) {
          switch (_viewModel.hardwareState) {
            case CameraHardwareState.uninitialized:
            case CameraHardwareState.initializing:
              return const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(
                      color: MazphereColors.electricCyan,
                    ),
                    SizedBox(height: 14),
                    Text('Initializing camera sensor...'),
                  ],
                ),
              );

            case CameraHardwareState.permissionDenied:
              final permFailure = _viewModel.failure is PermissionFailure
                  ? _viewModel.failure! as PermissionFailure
                  : null;
              return MazphereErrorState(
                icon: Icons.no_photography_outlined,
                title: 'Camera Permission Required',
                message: _viewModel.failure?.message ??
                    'Grant camera access to preview and capture source frames.',
                primaryLabel: permFailure?.isPermanentlyDenied == true
                    ? 'Open App Settings'
                    : 'Grant Camera Permission',
                onPrimaryAction: () async {
                  if (permFailure?.isPermanentlyDenied == true) {
                    await _viewModel.openSettings();
                  } else {
                    await _viewModel.initialize();
                  }
                },
                secondaryLabel: 'Back to Home',
                onSecondaryAction: () => Navigator.of(context).pop(),
              );

            case CameraHardwareState.error:
              return MazphereErrorState(
                icon: Icons.videocam_off_outlined,
                title: 'Camera Initialization Error',
                message: _viewModel.failure?.message ??
                    'Unable to initialize device camera.',
                technicalDetails: _viewModel.failure?.technicalDetails,
                primaryLabel: 'Retry Camera',
                onPrimaryAction: _viewModel.initialize,
                secondaryLabel: 'Back to Home',
                onSecondaryAction: () => Navigator.of(context).pop(),
              );

            case CameraHardwareState.ready:
            case CameraHardwareState.capturing:
              return _buildLiveCameraBody(context);
          }
        },
      ),
    );
  }

  Widget _buildLiveCameraBody(BuildContext context) {
    final ctrl = _viewModel.cameraGateway.controller;
    final frames = _viewModel.capturedFrames;

    return Column(
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (ctrl != null && ctrl.value.isInitialized)
                Center(child: CameraPreview(ctrl))
              else
                const Center(
                  child: Text(
                    'Camera preview unavailable in headless mode.',
                    style: TextStyle(color: MazphereColors.textSecondary),
                  ),
                ),
              if (_viewModel.failure != null)
                Positioned(
                  top: 12,
                  left: 16,
                  right: 16,
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: MazphereColors.danger.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _viewModel.failure!.message,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (frames.isNotEmpty)
          SizedBox(
            height: 92,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              scrollDirection: Axis.horizontal,
              itemCount: frames.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) => _CapturedFrameThumb(
                frame: frames[index],
                onDelete: () => _viewModel.deleteFrame(frames[index].id),
                onRecapture: () => _viewModel.recaptureFrame(frames[index].id),
              ),
            ),
          ),
        Container(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          color: MazphereColors.midnightNavy,
          child: Row(
            children: [
              Text(
                '${frames.length} captured',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Spacer(),
              GestureDetector(
                onTap: _viewModel.hardwareState == CameraHardwareState.capturing
                    ? null
                    : _viewModel.captureSingleFrame,
                child: Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: MazphereColors.electricCyan,
                      width: 3,
                    ),
                  ),
                  padding: const EdgeInsets.all(5),
                  child: Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color:
                          _viewModel.hardwareState ==
                                  CameraHardwareState.capturing
                              ? MazphereColors.textMuted
                              : MazphereColors.textPrimary,
                    ),
                  ),
                ),
              ),
              const Spacer(),
              FilledButton(
                onPressed: frames.length >= 2 ? _sendToStitcher : null,
                child: const Text('Stitch'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CapturedFrameThumb extends StatelessWidget {
  const _CapturedFrameThumb({
    required this.frame,
    required this.onDelete,
    required this.onRecapture,
  });

  final CapturedFrame frame;
  final VoidCallback onDelete;
  final VoidCallback onRecapture;

  @override
  Widget build(BuildContext context) {
    final file = File(frame.filePath);
    return GestureDetector(
      onTap: () => showModalBottomSheet<void>(
        context: context,
        backgroundColor: MazphereColors.surfaceNavy,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(
                  Icons.replay,
                  color: MazphereColors.electricCyan,
                ),
                title: Text('Recapture Frame #${frame.sequenceIndex}'),
                onTap: () {
                  Navigator.pop(ctx);
                  onRecapture();
                },
              ),
              ListTile(
                leading: const Icon(
                  Icons.delete_outline,
                  color: MazphereColors.danger,
                ),
                title: Text('Delete Frame #${frame.sequenceIndex}'),
                onTap: () {
                  Navigator.pop(ctx);
                  onDelete();
                },
              ),
            ],
          ),
        ),
      ),
      child: Stack(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 66,
              height: 72,
              child: file.existsSync()
                  ? Image.file(file, fit: BoxFit.cover)
                  : Container(
                      color: MazphereColors.elevatedNavy,
                      child: const Icon(Icons.image_outlined),
                    ),
            ),
          ),
          Positioned(
            bottom: 4,
            left: 4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: MazphereColors.deepNavy.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '#${frame.sequenceIndex}',
                style: const TextStyle(fontSize: 10, color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
