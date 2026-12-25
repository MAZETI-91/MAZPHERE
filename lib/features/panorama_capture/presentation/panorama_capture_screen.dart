import 'package:flutter/material.dart';

import '../../../core/di/mazphere_dependencies.dart';
import '../../../core/errors/app_failure.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/models/capture_profile.dart';
import '../../../core/theme/mazphere_theme.dart';
import '../../../shared/widgets/mazphere_widgets.dart';
import '../../camera/domain/camera_repository.dart';
import '../../panorama_processing/presentation/processing_screen.dart';
import 'guided_capture_controller.dart';
import 'progressive_spherical_canvas.dart';

/// Redesigned Milestone 1.1 PanoramaCaptureScreen centered on an immersive
/// dark-to-lit Progressive Spherical Preview with adaptive environment profiles
/// and indoor parallax guidance.
class PanoramaCaptureScreen extends StatefulWidget {
  const PanoramaCaptureScreen({
    super.key,
    required this.dependencies,
    this.initialMode = CaptureMode.horizontalRing360,
    this.initialProfile = CaptureEnvironmentProfile.smallIndoor,
  });

  final MazphereDependencies dependencies;
  final CaptureMode initialMode;
  final CaptureEnvironmentProfile initialProfile;

  @override
  State<PanoramaCaptureScreen> createState() => _PanoramaCaptureScreenState();
}

class _PanoramaCaptureScreenState extends State<PanoramaCaptureScreen>
    with SingleTickerProviderStateMixin {
  late final GuidedCaptureController _controller;
  late final AnimationController _revealFlashController;
  int _lastSeenRevealGen = 0;

  @override
  void initState() {
    super.initState();
    _revealFlashController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _controller = GuidedCaptureController(
      permissionGateway: widget.dependencies.permissionGateway,
      cameraGateway: widget.dependencies.cameraGatewayFactory(),
      orientationGateway: widget.dependencies.orientationGatewayFactory(),
      storageRepository: widget.dependencies.storageRepository,
      initialMode: widget.initialMode,
      initialProfile: widget.initialProfile,
    );
    _controller.addListener(_handleRevealPulse);
    _controller.initialize();
  }

  void _handleRevealPulse() {
    if (_controller.revealGeneration != _lastSeenRevealGen) {
      _lastSeenRevealGen = _controller.revealGeneration;
      _revealFlashController.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleRevealPulse);
    _revealFlashController.dispose();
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
      backgroundColor: const Color(0xFF050811),
      body: SafeArea(
        child: AnimatedBuilder(
          animation: Listenable.merge([_controller, _revealFlashController]),
          builder: (context, _) {
            switch (_controller.hardwareState) {
              case CameraHardwareState.uninitialized:
              case CameraHardwareState.initializing:
                return _buildLoadingView();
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
                return _buildProgressiveCaptureStudio(context);
            }
          },
        ),
      ),
    );
  }

  Widget _buildLoadingView() {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: MazphereColors.electricCyan),
          SizedBox(height: 16),
          Text('Calibrating Camera2 FOV & orientation sensors...'),
        ],
      ),
    );
  }

  Widget _buildProgressiveCaptureStudio(BuildContext context) {
    final guidance = _controller.alignmentGuidance;
    final profile = _controller.profileConfig;
    final overlapPct =
        (_controller.plan.nominalHorizontalOverlapRatio * 100).round();
    final stepText = _controller.plan.effectiveHorizontalStepDeg.toStringAsFixed(0);
    final flashOpacity = 1.0 - _revealFlashController.value;
    final revealOpacity = _revealFlashController.isAnimating ? flashOpacity : 0.0;

    return Column(
      children: [
        // Top minimal control header: close, profile pill, mode pill, tools
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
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
                    children: [
                      // Profile selector trigger
                      _CompactPillButton(
                        icon: profile.showStrongParallaxWarning
                            ? Icons.meeting_room_outlined
                            : profile.profile ==
                                    CaptureEnvironmentProfile.outdoor
                                ? Icons.landscape_outlined
                                : Icons.domain_outlined,
                        label: '${profile.profile.label} ($stepText°)',
                        highlighted: true,
                        onTap: () => _showProfileAndModeSheet(context),
                      ),
                      const SizedBox(width: 6),
                      // Coverage mode selector trigger
                      _CompactPillButton(
                        icon: _controller.mode.supportsFullSphereCoverage
                            ? Icons.public
                            : Icons.panorama_horizontal_outlined,
                        label: _controller.mode.shortLabel,
                        highlighted: false,
                        onTap: () => _showProfileAndModeSheet(context),
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Indoor Parallax & Capture Tips',
                onPressed: () => _showParallaxGuideSheet(context),
                icon: Icon(
                  Icons.tips_and_updates_outlined,
                  color: profile.showStrongParallaxWarning
                      ? MazphereColors.warning
                      : MazphereColors.electricCyan,
                  size: 20,
                ),
              ),
              IconButton(
                tooltip: _controller.isPaused ? 'Resume Capture' : 'Pause Capture',
                onPressed: _controller.togglePaused,
                icon: Icon(
                  _controller.isPaused
                      ? Icons.play_arrow_rounded
                      : Icons.pause_rounded,
                  color: _controller.isPaused
                      ? MazphereColors.warning
                      : MazphereColors.textPrimary,
                  size: 22,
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
            ],
          ),
        ),

        // Compact honest coverage + indoor parallax advisory banner
        if (profile.showStrongParallaxWarning)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
            child: GestureDetector(
              onTap: () => _showParallaxGuideSheet(context),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: MazphereColors.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: MazphereColors.warning.withValues(alpha: 0.4),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 15,
                      color: MazphereColors.warning,
                    ),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Small Indoor: pivot around camera lens, avoid stepping sideways, pause before shot.',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: MazphereColors.warning,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      size: 16,
                      color: MazphereColors.warning,
                    ),
                  ],
                ),
              ),
            ),
          ),

        // PRIMARY VISUAL ELEMENT: Progressive Dark-to-Lit Spherical Preview Canvas
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ProgressiveSphericalCanvas(
                  sphereImage: _controller.sphereSnapshot.uiImage,
                  cameraController: _controller.cameraGateway.controller,
                  currentYawDeg: _controller.orientation.yawDeg,
                  currentPitchDeg: _controller.orientation.pitchDeg,
                  currentRollDeg: _controller.orientation.rollDeg,
                  cameraHorizontalFovDeg:
                      _controller.calibration.portraitHorizontalFovDeg,
                  cameraVerticalFovDeg:
                      _controller.calibration.portraitVerticalFovDeg,
                  targets: _controller.plan.targets,
                  capturedTargetIds: _controller.capturedTargetIds,
                  activeTarget: _controller.activeTarget,
                  guidance: guidance,
                  sensorLive: _controller.orientation.isSensorLive,
                  isPaused: _controller.isPaused,
                  showFullSphereMap: _controller.showFullSphereMap,
                  autoCaptureDwellProgress:
                      _controller.autoCaptureDwellProgress,
                  revealFlashOpacity: revealOpacity,
                  onTargetSelected: (idx) {
                    _controller.selectTarget(idx);
                    if (_controller.showFullSphereMap) {
                      _controller.toggleFullSphereMap();
                    }
                  },
                ),

                // Top-left live spherical telemetry & honest preview disclaimer
                Positioned(
                  top: 10,
                  left: 10,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF050811).withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(color: MazphereColors.borderNavy),
                        ),
                        child: Text(
                          '${_controller.activeTarget.row.label} · '
                          'Y ${_controller.orientation.yawDeg.round()}° · '
                          'P ${_controller.orientation.pitchDeg.round()}°',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: MazphereColors.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF050811).withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'PRE-STITCH PREVIEW · ${_controller.calibration.summaryLabel}',
                          style: const TextStyle(
                            fontSize: 9.5,
                            color: MazphereColors.textMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Top-right dark-to-lit 2:1 Equirectangular Mini-Map (tap to expand/collapse)
                Positioned(
                  top: 10,
                  right: 10,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      MiniSphereProgressMap(
                        sphereImage: _controller.sphereSnapshot.uiImage,
                        currentYawDeg: _controller.orientation.yawDeg,
                        currentPitchDeg: _controller.orientation.pitchDeg,
                        cameraHorizontalFovDeg:
                            _controller.calibration.portraitHorizontalFovDeg,
                        cameraVerticalFovDeg:
                            _controller.calibration.portraitVerticalFovDeg,
                        targets: _controller.plan.targets,
                        capturedTargetIds: _controller.capturedTargetIds,
                        activeTarget: _controller.activeTarget,
                        onTap: _controller.toggleFullSphereMap,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _controller.showFullSphereMap
                            ? 'Tap map for Live View'
                            : 'Tap map for 360° Map',
                        style: const TextStyle(
                          fontSize: 9.5,
                          color: MazphereColors.electricCyan,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),

                // Bottom-center inside canvas: live warning / confirmation + instruction pill
                Positioned(
                  left: 14,
                  right: 14,
                  bottom: 12,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_controller.liveCaptureWarning != null)
                        Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: MazphereColors.warning.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _controller.liveCaptureWarning!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 11,
                              color: MazphereColors.deepNavy,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF050811).withValues(alpha: 0.86),
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: _controller.isPaused
                                ? MazphereColors.warning
                                : guidance.isReadyForAutoCapture
                                    ? MazphereColors.electricCyan
                                    : MazphereColors.borderNavy,
                          ),
                        ),
                        child: Text(
                          _controller.isPaused
                              ? 'Capture paused — tap Play to resume'
                              : _controller.orientation.isSensorLive
                                  ? guidance.instruction
                                  : 'Rotate ~$stepText° per shot (~$overlapPct% overlap) & tap shutter',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: _controller.isPaused
                                ? MazphereColors.warning
                                : guidance.isReadyForAutoCapture
                                    ? MazphereColors.electricCyan
                                    : MazphereColors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),

        // Progress strip + target management trigger
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_controller.capturedFrames.length} / ${_controller.plan.totalTargets} captured · '
                      '~$overlapPct% overlap',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _showTargetsAndRetakeSheet(context),
                    style: TextButton.styleFrom(
                      foregroundColor: MazphereColors.electricCyan,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.tune, size: 15),
                    label: const Text(
                      'Targets / Retake',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: _controller.completionProgress,
                  minHeight: 5,
                  backgroundColor: MazphereColors.elevatedNavy,
                  color: MazphereColors.electricCyan,
                ),
              ),
            ],
          ),
        ),

        // Minimal bottom photography controls
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
          child: Row(
            children: [
              // Undo + Auto toggle cluster
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Undo Last Shot',
                    onPressed: _controller.capturedFrames.isEmpty
                        ? null
                        : _controller.deleteLastFrame,
                    style: IconButton.styleFrom(
                      backgroundColor: MazphereColors.surfaceNavy,
                      side: const BorderSide(color: MazphereColors.borderNavy),
                    ),
                    icon: const Icon(Icons.undo, size: 20),
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    'Undo',
                    style: TextStyle(
                      fontSize: 10,
                      color: MazphereColors.textMuted,
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 10),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: _controller.autoCaptureEnabled
                        ? 'Disable Auto-Capture'
                        : 'Enable Steady Auto-Capture',
                    onPressed: () => _controller.setAutoCaptureEnabled(
                      !_controller.autoCaptureEnabled,
                    ),
                    style: IconButton.styleFrom(
                      backgroundColor: _controller.autoCaptureEnabled
                          ? MazphereColors.electricCyan.withValues(alpha: 0.2)
                          : MazphereColors.surfaceNavy,
                      side: BorderSide(
                        color: _controller.autoCaptureEnabled
                            ? MazphereColors.electricCyan
                            : MazphereColors.borderNavy,
                      ),
                    ),
                    icon: Icon(
                      Icons.auto_mode,
                      size: 20,
                      color: _controller.autoCaptureEnabled
                          ? MazphereColors.electricCyan
                          : MazphereColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _controller.autoCaptureEnabled ? 'Auto ON' : 'Manual',
                    style: TextStyle(
                      fontSize: 10,
                      color: _controller.autoCaptureEnabled
                          ? MazphereColors.electricCyan
                          : MazphereColors.textMuted,
                    ),
                  ),
                ],
              ),
              const Spacer(),
              // Primary shutter trigger
              GestureDetector(
                onTap:
                    (_controller.hardwareState == CameraHardwareState.capturing ||
                            _controller.isPaused)
                        ? null
                        : () => _controller.captureCurrentTarget(),
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: _controller.isPaused
                          ? MazphereColors.warning
                          : guidance.isReadyForAutoCapture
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
                          : guidance.isReadyForAutoCapture
                              ? MazphereColors.electricCyan
                              : MazphereColors.textPrimary,
                    ),
                  ),
                ),
              ),
              const Spacer(),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: _controller.isExposureLocked
                        ? 'Unlock AE/AF'
                        : 'Lock AE/AF',
                    onPressed: _controller.toggleExposureLock,
                    style: IconButton.styleFrom(
                      backgroundColor: MazphereColors.surfaceNavy,
                      side: BorderSide(
                        color: _controller.isExposureLocked
                            ? MazphereColors.electricCyan
                            : MazphereColors.borderNavy,
                      ),
                    ),
                    icon: Icon(
                      _controller.isExposureLocked
                          ? Icons.lock
                          : Icons.lock_open_outlined,
                      size: 18,
                      color: _controller.isExposureLocked
                          ? MazphereColors.electricCyan
                          : MazphereColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _controller.isExposureLocked ? 'AE Lock' : 'AE Auto',
                    style: const TextStyle(
                      fontSize: 10,
                      color: MazphereColors.textMuted,
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed:
                    _controller.canFinishAndStitch ? _finishAndStitch : null,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 14,
                  ),
                ),
                child: const Text('Stitch'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _showProfileAndModeSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: MazphereColors.surfaceNavy,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'CAPTURE ENVIRONMENT PROFILE',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              const SizedBox(height: 10),
              ...CaptureProfileCatalog.all.map((cfg) {
                final selected = cfg.profile == _controller.profile;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: selected
                            ? MazphereColors.electricCyan
                            : MazphereColors.borderNavy,
                      ),
                    ),
                    tileColor: selected
                        ? MazphereColors.electricCyan.withValues(alpha: 0.1)
                        : MazphereColors.elevatedNavy.withValues(alpha: 0.4),
                    title: Text(
                      cfg.profile.label,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      '${cfg.subtitle}\n${cfg.targetEnvironments}',
                      style: const TextStyle(fontSize: 12),
                    ),
                    trailing: selected
                        ? const Icon(
                            Icons.check_circle,
                            color: MazphereColors.electricCyan,
                          )
                        : null,
                    onTap: () {
                      Navigator.pop(ctx);
                      _controller.changeProfile(cfg.profile);
                    },
                  ),
                );
              }),
              const SizedBox(height: 12),
              Text(
                'SPHERICAL COVERAGE MODE',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: CaptureMode.values.map((m) {
                  final selected = m == _controller.mode;
                  return ChoiceChip(
                    label: Text(m.label),
                    selected: selected,
                    onSelected: (_) {
                      Navigator.pop(ctx);
                      _controller.changeMode(m);
                    },
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showParallaxGuideSheet(BuildContext context) {
    final cfg = _controller.profileConfig;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: MazphereColors.surfaceNavy,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.tips_and_updates,
                    color: MazphereColors.warning,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${cfg.profile.label} Parallax & Stability Guide',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ...cfg.parallaxGuidanceTips.map(
                (tip) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 5),
                        child: Icon(
                          Icons.circle,
                          size: 6,
                          color: MazphereColors.electricCyan,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          tip,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showTargetsAndRetakeSheet(BuildContext context) {
    final targets = _controller.plan.targets;
    final framesByTarget = {
      for (final f in _controller.capturedFrames)
        if (f.targetId != null) f.targetId!: f,
    };

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: MazphereColors.surfaceNavy,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.55,
        maxChildSize: 0.85,
        builder: (_, scrollCtrl) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Row(
                children: [
                  Text(
                    'SPHERICAL TARGETS (${_controller.capturedFrames.length}/${targets.length})',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  const Spacer(),
                  Text(
                    _controller.coverageHonestyNote.contains('horizontal')
                        ? 'Horizontal band'
                        : 'Multi-row sphere',
                    style: const TextStyle(
                      fontSize: 11,
                      color: MazphereColors.electricCyan,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                controller: scrollCtrl,
                itemCount: targets.length,
                itemBuilder: (_, idx) {
                  final t = targets[idx];
                  final frame = framesByTarget[t.id];
                  final active = idx == _controller.activeTarget.index;
                  return ListTile(
                    leading: Icon(
                      frame != null
                          ? Icons.check_circle
                          : active
                              ? Icons.radio_button_checked
                              : Icons.circle_outlined,
                      color: frame != null
                          ? MazphereColors.success
                          : active
                              ? MazphereColors.electricCyan
                              : MazphereColors.textMuted,
                    ),
                    title: Text(
                      'Target #${t.index + 1} · ${t.row.label}',
                      style: const TextStyle(fontSize: 14),
                    ),
                    subtitle: Text(
                      'Yaw ${t.targetYawDeg.round()}° · Pitch ${t.targetPitchDeg.round()}°'
                      '${frame != null ? ' · Captured (${frame.width}×${frame.height})' : ' · Uncaptured'}',
                      style: const TextStyle(fontSize: 11),
                    ),
                    trailing: frame != null
                        ? TextButton(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _controller
                                  .deleteFrameAndPrepareRecapture(frame.id);
                            },
                            child: const Text('Retake'),
                          )
                        : TextButton(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _controller.selectTarget(idx);
                            },
                            child: const Text('Aim'),
                          ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompactPillButton extends StatelessWidget {
  const _CompactPillButton({
    required this.icon,
    required this.label,
    required this.highlighted,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: highlighted
              ? MazphereColors.electricCyan.withValues(alpha: 0.16)
              : MazphereColors.surfaceNavy,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: highlighted
                ? MazphereColors.electricCyan
                : MazphereColors.borderNavy,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: highlighted
                  ? MazphereColors.electricCyan
                  : MazphereColors.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: highlighted
                    ? MazphereColors.electricCyan
                    : MazphereColors.textPrimary,
              ),
            ),
            const SizedBox(width: 2),
            const Icon(
              Icons.keyboard_arrow_down,
              size: 14,
              color: MazphereColors.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}
