import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../../../core/di/mazphere_dependencies.dart';
import '../../../core/errors/app_failure.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/theme/mazphere_theme.dart';
import '../../../shared/widgets/mazphere_widgets.dart';
import '../../camera/domain/camera_repository.dart';
import '../../panorama_processing/presentation/processing_screen.dart';
import '../domain/guided_capture_plan.dart';
import 'guided_capture_controller.dart';

/// Guided 360° & multi-row panorama capture experience with spherical alignment HUD.
class PanoramaCaptureScreen extends StatefulWidget {
  const PanoramaCaptureScreen({
    super.key,
    required this.dependencies,
    this.initialMode = CaptureMode.horizontalRing360,
  });

  final MazphereDependencies dependencies;
  final CaptureMode initialMode;

  @override
  State<PanoramaCaptureScreen> createState() => _PanoramaCaptureScreenState();
}

class _PanoramaCaptureScreenState extends State<PanoramaCaptureScreen> {
  late final GuidedCaptureController _controller;

  @override
  void initState() {
    super.initState();
    _controller = GuidedCaptureController(
      permissionGateway: widget.dependencies.permissionGateway,
      cameraGateway: widget.dependencies.cameraGatewayFactory(),
      orientationGateway: widget.dependencies.orientationGatewayFactory(),
      storageRepository: widget.dependencies.storageRepository,
      initialMode: widget.initialMode,
    );
    _controller.initialize();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _finishAndStitch() async {
    final finalized = await _controller.finalizeSessionForStitching();
    if (finalized == null || !mounted) return;

    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ProcessingScreen(
          dependencies: widget.dependencies,
          session: finalized,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: MazphereColors.deepNavy,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            switch (_controller.hardwareState) {
              case CameraHardwareState.uninitialized:
              case CameraHardwareState.initializing:
                return _buildLoadingView(context);
              case CameraHardwareState.permissionDenied:
                final pf = _controller.failure is PermissionFailure
                    ? _controller.failure! as PermissionFailure
                    : null;
                return MazphereErrorState(
                  icon: Icons.no_photography_outlined,
                  title: 'Camera Permission Needed',
                  message: _controller.failure?.message ??
                      'MAZPHERE requires camera access for guided 360° capture.',
                  primaryLabel: pf?.isPermanentlyDenied == true
                      ? 'Open System Settings'
                      : 'Request Permission',
                  onPrimaryAction: () async {
                    if (pf?.isPermanentlyDenied == true) {
                      await _controller.openSettings();
                    } else {
                      await _controller.initialize();
                    }
                  },
                  secondaryLabel: 'Back',
                  onSecondaryAction: () => Navigator.of(context).pop(),
                );
              case CameraHardwareState.error:
                return MazphereErrorState(
                  icon: Icons.videocam_off_outlined,
                  title: 'Camera Unavailable',
                  message: _controller.failure?.message ??
                      'Could not start camera preview.',
                  technicalDetails: _controller.failure?.technicalDetails,
                  primaryLabel: 'Retry',
                  onPrimaryAction: _controller.initialize,
                  secondaryLabel: 'Back',
                  onSecondaryAction: () => Navigator.of(context).pop(),
                );
              case CameraHardwareState.ready:
              case CameraHardwareState.capturing:
                return _buildGuidedCaptureHud(context);
            }
          },
        ),
      ),
    );
  }

  Widget _buildLoadingView(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: MazphereColors.electricCyan),
          SizedBox(height: 16),
          Text('Calibrating camera & orientation sensors...'),
        ],
      ),
    );
  }

  Widget _buildGuidedCaptureHud(BuildContext context) {
    final ctrl = _controller.cameraGateway.controller;
    final guidance = _controller.alignmentGuidance;
    final overlapPct =
        (_controller.plan.nominalHorizontalOverlapRatio * 100).round();

    return Column(
      children: [
        // Top HUD bar: back, mode switcher, sensor controls
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: Row(
            children: [
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, color: MazphereColors.textPrimary),
              ),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: CaptureMode.values.map((m) {
                      final selected = m == _controller.mode;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(m.shortLabel),
                          selected: selected,
                          selectedColor:
                              MazphereColors.electricCyan.withValues(alpha: 0.2),
                          side: BorderSide(
                            color: selected
                                ? MazphereColors.electricCyan
                                : MazphereColors.borderNavy,
                          ),
                          labelStyle: TextStyle(
                            color: selected
                                ? MazphereColors.electricCyan
                                : MazphereColors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                          onSelected: (_) => _controller.changeMode(m),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Recenter Yaw 0°',
                onPressed: _controller.recenterOrientation,
                icon: const Icon(
                  Icons.explore_outlined,
                  color: MazphereColors.electricCyan,
                  size: 20,
                ),
              ),
              IconButton(
                tooltip: _controller.isExposureLocked
                    ? 'Unlock Exposure'
                    : 'Lock Exposure',
                onPressed: _controller.toggleExposureLock,
                icon: Icon(
                  _controller.isExposureLocked
                      ? Icons.lock
                      : Icons.lock_open_outlined,
                  color: _controller.isExposureLocked
                      ? MazphereColors.electricCyan
                      : MazphereColors.textSecondary,
                  size: 20,
                ),
              ),
            ],
          ),
        ),

        // Honest coverage mode disclosure strip
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
          child: Row(
            children: [
              Icon(
                _controller.mode.supportsFullSphereCoverage
                    ? Icons.public
                    : Icons.info_outline,
                size: 14,
                color: _controller.mode.supportsFullSphereCoverage
                    ? MazphereColors.electricCyan
                    : MazphereColors.warning,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _controller.coverageHonestyNote,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: MazphereColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 6),

        // Center live camera preview + Spherical Reticle HUD
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (ctrl != null && ctrl.value.isInitialized)
                  CameraPreview(ctrl)
                else
                  Container(
                    color: MazphereColors.midnightNavy,
                    child: const Center(
                      child: Text(
                        'Live camera preview requires hardware camera.',
                        style: TextStyle(color: MazphereColors.textSecondary),
                      ),
                    ),
                  ),

                // Spherical alignment crosshair + target ring + artificial horizon
                IgnorePointer(
                  child: CustomPaint(
                    painter: _SphericalReticlePainter(
                      guidance: guidance,
                      sensorLive: _controller.orientation.isSensorLive,
                    ),
                  ),
                ),

                // Top-left live telemetry readout
                Positioned(
                  top: 12,
                  left: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: MazphereColors.deepNavy.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: MazphereColors.borderNavy),
                    ),
                    child: Text(
                      '${_controller.activeTarget.row.label} · '
                      'Yaw ${_controller.orientation.yawDeg.round()}° · '
                      'Pitch ${_controller.orientation.pitchDeg.round()}°',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: MazphereColors.textPrimary,
                      ),
                    ),
                  ),
                ),

                // Top-right auto-capture toggle pill
                Positioned(
                  top: 10,
                  right: 12,
                  child: GestureDetector(
                    onTap: () => _controller.setAutoCaptureEnabled(
                      !_controller.autoCaptureEnabled,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: _controller.autoCaptureEnabled
                            ? MazphereColors.electricCyan.withValues(alpha: 0.22)
                            : MazphereColors.deepNavy.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _controller.autoCaptureEnabled
                              ? MazphereColors.electricCyan
                              : MazphereColors.borderNavy,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.auto_mode,
                            size: 13,
                            color: _controller.autoCaptureEnabled
                                ? MazphereColors.electricCyan
                                : MazphereColors.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _controller.autoCaptureEnabled
                                ? 'Auto: ON'
                                : 'Auto: OFF',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: _controller.autoCaptureEnabled
                                  ? MazphereColors.electricCyan
                                  : MazphereColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // Bottom guidance pill inside viewfinder
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 14,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: MazphereColors.deepNavy.withValues(alpha: 0.82),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: guidance.isAligned
                              ? MazphereColors.electricCyan
                              : MazphereColors.borderNavy,
                        ),
                      ),
                      child: Text(
                        _controller.orientation.isSensorLive
                            ? guidance.instruction
                            : 'Rotate steadily (~30° steps, ~$overlapPct% overlap) & tap shutter',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: guidance.isAligned
                              ? MazphereColors.electricCyan
                              : MazphereColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        // Target sequence progress dots + overlap metric
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Column(
            children: [
              Row(
                children: [
                  Text(
                    'Target ${_controller.activeTarget.index + 1}/${_controller.plan.totalTargets} '
                    '(${_controller.capturedFrames.length} captured)',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Spacer(),
                  Text(
                    '~$overlapPct% overlap',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: MazphereColors.electricCyan,
                        ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 16,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _controller.plan.targets.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 6),
                  itemBuilder: (context, idx) {
                    final t = _controller.plan.targets[idx];
                    final done = _controller.capturedTargetIds.contains(t.id);
                    final active = idx == _controller.activeTarget.index;
                    return GestureDetector(
                      onTap: () => _controller.selectTarget(idx),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: active ? 22 : 12,
                        height: 12,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          color: done
                              ? MazphereColors.success
                              : active
                                  ? MazphereColors.electricCyan
                                  : MazphereColors.elevatedNavy,
                          border: Border.all(
                            color: active
                                ? MazphereColors.electricCyan
                                : MazphereColors.borderNavy,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),

        // Optional captured frame filmstrip with delete/recapture
        if (_controller.capturedFrames.isNotEmpty)
          SizedBox(
            height: 62,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              scrollDirection: Axis.horizontal,
              itemCount: _controller.capturedFrames.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, idx) {
                final frame = _controller.capturedFrames[idx];
                final file = File(frame.filePath);
                return GestureDetector(
                  onTap: () => _showFrameOptions(context, frame),
                  child: Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 48,
                          height: 50,
                          child: file.existsSync()
                              ? Image.file(file, fit: BoxFit.cover)
                              : Container(color: MazphereColors.elevatedNavy),
                        ),
                      ),
                      Positioned(
                        right: 2,
                        top: 2,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          decoration: BoxDecoration(
                            color: MazphereColors.deepNavy.withValues(alpha: 0.8),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '${frame.sequenceIndex}',
                            style: const TextStyle(
                              fontSize: 9,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),

        // Bottom camera control bar
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
          child: Row(
            children: [
              SizedBox(
                width: 96,
                child: OutlinedButton.icon(
                  onPressed: _controller.capturedFrames.isEmpty
                      ? null
                      : _controller.deleteLastFrame,
                  icon: const Icon(Icons.undo, size: 16),
                  label: const Text('Undo'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              const Spacer(),
              GestureDetector(
                onTap:
                    _controller.hardwareState == CameraHardwareState.capturing
                        ? null
                        : _controller.captureCurrentTarget,
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: guidance.isAligned
                          ? MazphereColors.electricCyan
                          : MazphereColors.textPrimary,
                      width: 3.5,
                    ),
                  ),
                  padding: const EdgeInsets.all(5),
                  child: Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _controller.hardwareState ==
                              CameraHardwareState.capturing
                          ? MazphereColors.textMuted
                          : guidance.isAligned
                              ? MazphereColors.electricCyan
                              : MazphereColors.textPrimary,
                    ),
                  ),
                ),
              ),
              const Spacer(),
              SizedBox(
                width: 96,
                child: FilledButton(
                  onPressed:
                      _controller.canFinishAndStitch ? _finishAndStitch : null,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  child: const Text('Stitch'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _showFrameOptions(BuildContext context, CapturedFrame frame) {
    showModalBottomSheet<void>(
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
              title: Text(
                'Delete & Recapture Target #${frame.sequenceIndex} (${frame.row.label})',
              ),
              subtitle: const Text(
                'Removes this shot and selects its target on the HUD.',
              ),
              onTap: () {
                Navigator.pop(ctx);
                _controller.deleteFrameAndPrepareRecapture(frame.id);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _SphericalReticlePainter extends CustomPainter {
  const _SphericalReticlePainter({
    required this.guidance,
    required this.sensorLive,
  });

  final AlignmentGuidance guidance;
  final bool sensorLive;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);

    // Subtle artificial horizon roll line
    final rollRad = guidance.rollDeg * math.pi / 180.0;
    final horizonColor = guidance.isRollLevel
        ? MazphereColors.electricCyan.withValues(alpha: 0.45)
        : MazphereColors.warning.withValues(alpha: 0.75);
    final horizonPaint = Paint()
      ..color = horizonColor
      ..strokeWidth = 1.4;

    final halfLen = size.width * 0.28;
    final dx = math.cos(-rollRad) * halfLen;
    final dy = math.sin(-rollRad) * halfLen;
    canvas.drawLine(
      Offset(center.dx - dx, center.dy - dy),
      Offset(center.dx + dx, center.dy + dy),
      horizonPaint,
    );

    // Center camera reticle ring
    final centerRingPaint = Paint()
      ..color = guidance.isAligned
          ? MazphereColors.electricCyan
          : Colors.white.withValues(alpha: 0.8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = guidance.isAligned ? 2.8 : 1.8;
    canvas.drawCircle(center, 26, centerRingPaint);
    canvas.drawCircle(
      center,
      3.5,
      Paint()
        ..color = guidance.isAligned
            ? MazphereColors.electricCyan
            : Colors.white,
    );

    if (!sensorLive) return;

    // Project angular target offset (deltaYaw, deltaPitch) onto viewfinder plane.
    final pxPerDeg = size.width / 68.0;
    final rawOffsetX = guidance.deltaYawDeg * pxPerDeg;
    final rawOffsetY = -guidance.deltaPitchDeg * pxPerDeg;
    final maxR = math.min(size.width, size.height) * 0.36;
    final dist = math.sqrt(rawOffsetX * rawOffsetX + rawOffsetY * rawOffsetY);
    final clampedScale = dist > maxR ? maxR / dist : 1.0;

    final targetOffset = Offset(
      center.dx + rawOffsetX * clampedScale,
      center.dy + rawOffsetY * clampedScale,
    );

    // Guide line from center to target dot
    canvas.drawLine(
      center,
      targetOffset,
      Paint()
        ..color = MazphereColors.electricCyan.withValues(alpha: 0.5)
        ..strokeWidth = 1.5,
    );

    // Target alignment dot
    canvas.drawCircle(
      targetOffset,
      guidance.isAligned ? 14 : 11,
      Paint()
        ..color = guidance.isAligned
            ? MazphereColors.electricCyan.withValues(alpha: 0.3)
            : MazphereColors.electricCyan.withValues(alpha: 0.18),
    );
    canvas.drawCircle(
      targetOffset,
      11,
      Paint()
        ..color = MazphereColors.electricCyan
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2,
    );
  }

  @override
  bool shouldRepaint(covariant _SphericalReticlePainter oldDelegate) {
    return oldDelegate.guidance.deltaYawDeg != guidance.deltaYawDeg ||
        oldDelegate.guidance.deltaPitchDeg != guidance.deltaPitchDeg ||
        oldDelegate.guidance.rollDeg != guidance.rollDeg ||
        oldDelegate.guidance.isAligned != guidance.isAligned ||
        oldDelegate.sensorLive != sensorLive;
  }
}
