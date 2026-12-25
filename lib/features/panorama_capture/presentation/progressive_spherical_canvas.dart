import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../../../core/models/capture_models.dart';
import '../../../core/theme/mazphere_theme.dart';
import '../../../core/utils/orientation_math.dart';
import '../domain/guided_capture_plan.dart';

/// Immersive dark-to-lit Progressive Spherical Preview Canvas (Milestone 1.1 Task D).
///
/// Design:
/// - Starts completely dark (`#050811`) with subtle spherical meridians & Electric Cyan targets.
/// - As photos are captured, their projected regions appear progressively in spherical space
///   around the centered live camera optical aperture, while uncaptured regions remain dark.
/// - Supports toggling between:
///   1) Immersive Spherical Viewport (centered on live phone orientation with live camera window)
///   2) Full 360°×180° Dark-to-Lit Equirectangular Sphere Map overview
class ProgressiveSphericalCanvas extends StatelessWidget {
  const ProgressiveSphericalCanvas({
    super.key,
    required this.sphereImage,
    required this.cameraController,
    required this.currentYawDeg,
    required this.currentPitchDeg,
    required this.currentRollDeg,
    required this.cameraHorizontalFovDeg,
    required this.cameraVerticalFovDeg,
    required this.targets,
    required this.capturedTargetIds,
    required this.activeTarget,
    required this.guidance,
    required this.sensorLive,
    required this.isPaused,
    required this.showFullSphereMap,
    required this.autoCaptureDwellProgress,
    required this.revealFlashOpacity,
    this.onTargetSelected,
  });

  final ui.Image? sphereImage;
  final CameraController? cameraController;
  final double currentYawDeg;
  final double currentPitchDeg;
  final double currentRollDeg;
  final double cameraHorizontalFovDeg;
  final double cameraVerticalFovDeg;
  final List<CaptureTarget> targets;
  final Set<String> capturedTargetIds;
  final CaptureTarget activeTarget;
  final AlignmentGuidance guidance;
  final bool sensorLive;
  final bool isPaused;
  final bool showFullSphereMap;
  final double autoCaptureDwellProgress;
  final double revealFlashOpacity;
  final ValueChanged<int>? onTargetSelected;

  static const double _viewportSpanHorizontalDeg = 128.0;
  static const double _viewportSpanVerticalDeg = 104.0;

  @override
  Widget build(BuildContext context) {
    if (showFullSphereMap) {
      return _buildFullEquirectangularOverview(context);
    }
    return _buildImmersiveSphericalViewport(context);
  }

  Widget _buildImmersiveSphericalViewport(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;

        // Live optical aperture sized proportionally to camera FOV inside spherical viewport.
        final apertureW = (w * (cameraHorizontalFovDeg / _viewportSpanHorizontalDeg))
            .clamp(w * 0.34, w * 0.58);
        final apertureH = (h * (cameraVerticalFovDeg / _viewportSpanVerticalDeg))
            .clamp(h * 0.36, h * 0.64);

        final isAlignedReady = guidance.isReadyForAutoCapture && !isPaused;

        return ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Layer 1: Dark spherical canvas + progressively revealed captured regions
              CustomPaint(
                painter: _ImmersiveSphereBackgroundPainter(
                  sphereImage: sphereImage,
                  currentYawDeg: currentYawDeg,
                  currentPitchDeg: currentPitchDeg,
                  currentRollDeg: currentRollDeg,
                  viewportSpanHorizDeg: _viewportSpanHorizontalDeg,
                  viewportSpanVertDeg: _viewportSpanVerticalDeg,
                  revealFlashOpacity: revealFlashOpacity,
                ),
              ),

              // Layer 2: Centered Live Camera Optical Aperture (moves over dark sphere)
              Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: apertureW,
                  height: apertureH,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: isPaused
                          ? MazphereColors.warning.withValues(alpha: 0.7)
                          : isAlignedReady
                              ? MazphereColors.electricCyan
                              : Colors.white.withValues(alpha: 0.38),
                      width: isAlignedReady ? 2.2 : 1.3,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: isAlignedReady
                            ? MazphereColors.electricCyan.withValues(alpha: 0.28)
                            : Colors.black.withValues(alpha: 0.55),
                        blurRadius: 16,
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (cameraController != null &&
                          cameraController!.value.isInitialized)
                        FittedBox(
                          fit: BoxFit.cover,
                          child: SizedBox(
                            width: cameraController!.value.previewSize?.height ??
                                apertureW,
                            height: cameraController!.value.previewSize?.width ??
                                apertureH,
                            child: CameraPreview(cameraController!),
                          ),
                        )
                      else
                        Container(
                          color: const Color(0xFF0A1120),
                          child: const Center(
                            child: Icon(
                              Icons.videocam_outlined,
                              color: MazphereColors.textMuted,
                              size: 28,
                            ),
                          ),
                        ),
                      // Subtle corner frame brackets on the live optical window
                      if (isPaused)
                        Container(
                          color: MazphereColors.deepNavy.withValues(alpha: 0.72),
                          child: const Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.pause_circle_outline,
                                  color: MazphereColors.warning,
                                  size: 30,
                                ),
                                SizedBox(height: 6),
                                Text(
                                  'PAUSED',
                                  style: TextStyle(
                                    color: MazphereColors.warning,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                    letterSpacing: 1.4,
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

              // Layer 3: Spherical Target Markers, Horizon Roll Line, Reticle & Dwell Ring
              IgnorePointer(
                child: CustomPaint(
                  painter: _SphericalTargetsAndReticlePainter(
                    currentYawDeg: currentYawDeg,
                    currentPitchDeg: currentPitchDeg,
                    currentRollDeg: currentRollDeg,
                    viewportSpanHorizDeg: _viewportSpanHorizontalDeg,
                    viewportSpanVertDeg: _viewportSpanVerticalDeg,
                    targets: targets,
                    capturedTargetIds: capturedTargetIds,
                    activeTarget: activeTarget,
                    guidance: guidance,
                    sensorLive: sensorLive,
                    isPaused: isPaused,
                    dwellProgress: autoCaptureDwellProgress,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFullEquirectangularOverview(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Container(
        color: const Color(0xFF050811),
        padding: const EdgeInsets.all(14),
        child: Center(
          child: AspectRatio(
            aspectRatio: 2.0,
            child: LayoutBuilder(
              builder: (context, constraints) {
                return GestureDetector(
                  onTapUp: (details) {
                    if (onTargetSelected == null || targets.isEmpty) return;
                    final local = details.localPosition;
                    final tapYaw = OrientationMath.normalizeYawDeg(
                      (local.dx / constraints.maxWidth) * 360.0 - 180.0,
                    );
                    final tapPitch =
                        90.0 - (local.dy / constraints.maxHeight) * 180.0;
                    var bestIdx = 0;
                    var bestDist = double.infinity;
                    for (var i = 0; i < targets.length; i++) {
                      final d = OrientationMath.sphericalAngularDistanceDeg(
                        yaw1Deg: tapYaw,
                        pitch1Deg: tapPitch,
                        yaw2Deg: targets[i].targetYawDeg,
                        pitch2Deg: targets[i].targetPitchDeg,
                      );
                      if (d < bestDist) {
                        bestDist = d;
                        bestIdx = i;
                      }
                    }
                    if (bestDist <= 28.0) {
                      onTargetSelected!(bestIdx);
                    }
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: MazphereColors.electricCyan.withValues(alpha: 0.4),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: CustomPaint(
                      painter: _FullEquirectangularMapPainter(
                        sphereImage: sphereImage,
                        currentYawDeg: currentYawDeg,
                        currentPitchDeg: currentPitchDeg,
                        cameraHFovDeg: cameraHorizontalFovDeg,
                        cameraVFovDeg: cameraVerticalFovDeg,
                        targets: targets,
                        capturedTargetIds: capturedTargetIds,
                        activeTarget: activeTarget,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact floating 2:1 dark-to-lit equirectangular mini-map shown in the corner
/// of the immersive capture canvas so the user sees overall 360° fill progress.
class MiniSphereProgressMap extends StatelessWidget {
  const MiniSphereProgressMap({
    super.key,
    required this.sphereImage,
    required this.currentYawDeg,
    required this.currentPitchDeg,
    required this.cameraHorizontalFovDeg,
    required this.cameraVerticalFovDeg,
    required this.targets,
    required this.capturedTargetIds,
    required this.activeTarget,
    required this.onTap,
  });

  final ui.Image? sphereImage;
  final double currentYawDeg;
  final double currentPitchDeg;
  final double cameraHorizontalFovDeg;
  final double cameraVerticalFovDeg;
  final List<CaptureTarget> targets;
  final Set<String> capturedTargetIds;
  final CaptureTarget activeTarget;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 124,
        height: 62,
        decoration: BoxDecoration(
          color: const Color(0xFF050811),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: MazphereColors.electricCyan.withValues(alpha: 0.55),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.5),
              blurRadius: 8,
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: CustomPaint(
          painter: _FullEquirectangularMapPainter(
            sphereImage: sphereImage,
            currentYawDeg: currentYawDeg,
            currentPitchDeg: currentPitchDeg,
            cameraHFovDeg: cameraHorizontalFovDeg,
            cameraVFovDeg: cameraVerticalFovDeg,
            targets: targets,
            capturedTargetIds: capturedTargetIds,
            activeTarget: activeTarget,
            compact: true,
          ),
        ),
      ),
    );
  }
}

class _ImmersiveSphereBackgroundPainter extends CustomPainter {
  const _ImmersiveSphereBackgroundPainter({
    required this.sphereImage,
    required this.currentYawDeg,
    required this.currentPitchDeg,
    required this.currentRollDeg,
    required this.viewportSpanHorizDeg,
    required this.viewportSpanVertDeg,
    required this.revealFlashOpacity,
  });

  final ui.Image? sphereImage;
  final double currentYawDeg;
  final double currentPitchDeg;
  final double currentRollDeg;
  final double viewportSpanHorizDeg;
  final double viewportSpanVertDeg;
  final double revealFlashOpacity;

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Completely dark base canvas (#050811)
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF050811),
    );

    final cx = size.width * 0.5;
    final cy = size.height * 0.5;
    final pxPerDegX = size.width / viewportSpanHorizDeg;
    final pxPerDegY = size.height / viewportSpanVertDeg;

    canvas.save();
    canvas.translate(cx, cy);
    // Counter-rotate spherical sky/world by phone roll so captured horizon stays world-level.
    canvas.rotate(-currentRollDeg * math.pi / 180.0);

    // 2. Draw projected equirectangular sphere image (wrapped seamlessly across ±180°).
    if (sphereImage != null) {
      final imgW = sphereImage!.width.toDouble();
      final imgH = sphereImage!.height.toDouble();
      final fullSphereW = 360.0 * pxPerDegX;
      final fullSphereH = 180.0 * pxPerDegY;

      // Signed yaw in [-180, 180]: 0° maps to equirectangular center (u = imgW/2).
      final signedYaw = OrientationMath.signedAngularDeltaDeg(0.0, currentYawDeg);
      // Horizontal shift so world yaw == currentYawDeg lands at canvas origin (0, 0).
      final baseLeft = -(0.5 + signedYaw / 360.0) * fullSphereW;
      // Vertical shift so world pitch == currentPitchDeg lands at canvas origin (0, 0).
      // Equirectangular top = +90° (zenith), bottom = -90° (nadir).
      final baseTop = -(0.5 - currentPitchDeg / 180.0) * fullSphereH;

      final paint = Paint()..filterQuality = FilterQuality.medium;
      final srcRect = Rect.fromLTWH(0, 0, imgW, imgH);

      // Draw center + left/right periodic copies for seamless 360° wraparound panning.
      for (final wrapOffset in const [-1, 0, 1]) {
        final dstRect = Rect.fromLTWH(
          baseLeft + wrapOffset * fullSphereW,
          baseTop,
          fullSphereW,
          fullSphereH,
        );
        if (dstRect.right < -size.width || dstRect.left > size.width) continue;
        canvas.drawImageRect(sphereImage!, srcRect, dstRect, paint);
      }
    }

    // 3. Subtle dark-sphere spherical latitude/longitude guide gridlines.
    final gridPaint = Paint()
      ..color = MazphereColors.electricCyan.withValues(alpha: 0.11)
      ..strokeWidth = 0.8;
    final horizonPaint = Paint()
      ..color = MazphereColors.electricCyan.withValues(alpha: 0.28)
      ..strokeWidth = 1.2;

    for (var lat = -60.0; lat <= 60.0; lat += 30.0) {
      final y = -(lat - currentPitchDeg) * pxPerDegY;
      if (y.abs() > size.height) continue;
      canvas.drawLine(
        Offset(-size.width, y),
        Offset(size.width, y),
        lat == 0.0 ? horizonPaint : gridPaint,
      );
    }

    for (var lon = 0.0; lon < 360.0; lon += 30.0) {
      final dLon = OrientationMath.signedAngularDeltaDeg(currentYawDeg, lon);
      if (dLon.abs() > viewportSpanHorizDeg * 0.85) continue;
      final x = dLon * pxPerDegX;
      canvas.drawLine(
        Offset(x, -size.height),
        Offset(x, size.height),
        gridPaint,
      );
    }

    canvas.restore();

    // 4. Subtle reveal shimmer when a newly captured frame finishes projecting.
    if (revealFlashOpacity > 0.01) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..color = MazphereColors.electricCyan
              .withValues(alpha: (revealFlashOpacity * 0.18).clamp(0.0, 0.25)),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ImmersiveSphereBackgroundPainter oldDelegate) {
    return oldDelegate.sphereImage != sphereImage ||
        oldDelegate.currentYawDeg != currentYawDeg ||
        oldDelegate.currentPitchDeg != currentPitchDeg ||
        oldDelegate.currentRollDeg != currentRollDeg ||
        oldDelegate.revealFlashOpacity != revealFlashOpacity;
  }
}

class _SphericalTargetsAndReticlePainter extends CustomPainter {
  const _SphericalTargetsAndReticlePainter({
    required this.currentYawDeg,
    required this.currentPitchDeg,
    required this.currentRollDeg,
    required this.viewportSpanHorizDeg,
    required this.viewportSpanVertDeg,
    required this.targets,
    required this.capturedTargetIds,
    required this.activeTarget,
    required this.guidance,
    required this.sensorLive,
    required this.isPaused,
    required this.dwellProgress,
  });

  final double currentYawDeg;
  final double currentPitchDeg;
  final double currentRollDeg;
  final double viewportSpanHorizDeg;
  final double viewportSpanVertDeg;
  final List<CaptureTarget> targets;
  final Set<String> capturedTargetIds;
  final CaptureTarget activeTarget;
  final AlignmentGuidance guidance;
  final bool sensorLive;
  final bool isPaused;
  final double dwellProgress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final pxPerDegX = size.width / viewportSpanHorizDeg;
    final pxPerDegY = size.height / viewportSpanVertDeg;

    // 1. Project all nearby spherical targets onto the viewport.
    Offset? activeScreenPos;
    for (final target in targets) {
      final dYaw = OrientationMath.signedAngularDeltaDeg(
        currentYawDeg,
        target.targetYawDeg,
      );
      final dPitch = target.targetPitchDeg - currentPitchDeg;
      final isActive = target.id == activeTarget.id;
      final isDone = capturedTargetIds.contains(target.id);

      // Project with roll compensation around center.
      final rawX = dYaw * pxPerDegX;
      final rawY = -dPitch * pxPerDegY;
      final rollRad = -currentRollDeg * math.pi / 180.0;
      final rx = rawX * math.cos(rollRad) - rawY * math.sin(rollRad);
      final ry = rawX * math.sin(rollRad) + rawY * math.cos(rollRad);

      if (isActive) {
        // Clamp active target indicator to viewport boundary so user always sees direction.
        final maxR = math.min(size.width, size.height) * 0.42;
        final dist = math.sqrt(rx * rx + ry * ry);
        final scale = dist > maxR ? maxR / dist : 1.0;
        activeScreenPos = Offset(center.dx + rx * scale, center.dy + ry * scale);
        continue;
      }

      if (rx.abs() > size.width * 0.48 || ry.abs() > size.height * 0.48) {
        continue;
      }
      final pos = Offset(center.dx + rx, center.dy + ry);
      if (isDone) {
        canvas.drawCircle(
          pos,
          6,
          Paint()..color = MazphereColors.success.withValues(alpha: 0.85),
        );
        canvas.drawCircle(
          pos,
          6,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.7)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.1,
        );
      } else {
        canvas.drawCircle(
          pos,
          5.5,
          Paint()..color = MazphereColors.electricCyan.withValues(alpha: 0.16),
        );
        canvas.drawCircle(
          pos,
          5.5,
          Paint()
            ..color = MazphereColors.electricCyan.withValues(alpha: 0.65)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );
      }
    }

    // 2. Draw active next target marker & directional tether line.
    if (sensorLive && activeScreenPos != null && !isPaused) {
      canvas.drawLine(
        center,
        activeScreenPos,
        Paint()
          ..color = MazphereColors.electricCyan.withValues(alpha: 0.55)
          ..strokeWidth = 1.5,
      );
      canvas.drawCircle(
        activeScreenPos,
        15,
        Paint()..color = MazphereColors.electricCyan.withValues(alpha: 0.22),
      );
      canvas.drawCircle(
        activeScreenPos,
        11,
        Paint()
          ..color = MazphereColors.electricCyan
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4,
      );
    }

    // 3. Center alignment reticle + roll indicator + auto-capture dwell arc.
    final isLocked = guidance.isAligned && !isPaused;
    final reticleColor = isPaused
        ? MazphereColors.warning
        : (guidance.isReadyForAutoCapture
            ? MazphereColors.electricCyan
            : isLocked
                ? MazphereColors.warning
                : Colors.white.withValues(alpha: 0.85));

    canvas.drawCircle(
      center,
      24,
      Paint()
        ..color = reticleColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = isLocked ? 2.4 : 1.6,
    );
    canvas.drawCircle(center, 3.2, Paint()..color = reticleColor);

    if (dwellProgress > 0.01 && !isPaused) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: 29),
        -math.pi / 2,
        2 * math.pi * dwellProgress.clamp(0.0, 1.0),
        false,
        Paint()
          ..color = MazphereColors.electricCyan
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.2
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SphericalTargetsAndReticlePainter oldDelegate) {
    return oldDelegate.currentYawDeg != currentYawDeg ||
        oldDelegate.currentPitchDeg != currentPitchDeg ||
        oldDelegate.currentRollDeg != currentRollDeg ||
        oldDelegate.activeTarget.id != activeTarget.id ||
        oldDelegate.capturedTargetIds.length != capturedTargetIds.length ||
        oldDelegate.isPaused != isPaused ||
        oldDelegate.dwellProgress != dwellProgress;
  }
}

class _FullEquirectangularMapPainter extends CustomPainter {
  const _FullEquirectangularMapPainter({
    required this.sphereImage,
    required this.currentYawDeg,
    required this.currentPitchDeg,
    required this.cameraHFovDeg,
    required this.cameraVFovDeg,
    required this.targets,
    required this.capturedTargetIds,
    required this.activeTarget,
    this.compact = false,
  });

  final ui.Image? sphereImage;
  final double currentYawDeg;
  final double currentPitchDeg;
  final double cameraHFovDeg;
  final double cameraVFovDeg;
  final List<CaptureTarget> targets;
  final Set<String> capturedTargetIds;
  final CaptureTarget activeTarget;
  final bool compact;

  @override
  void paint(Canvas canvas, Size size) {
    // Dark uncaptured sphere canvas
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF050811),
    );

    if (sphereImage != null) {
      canvas.drawImageRect(
        sphereImage!,
        Rect.fromLTWH(
          0,
          0,
          sphereImage!.width.toDouble(),
          sphereImage!.height.toDouble(),
        ),
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.low,
      );
    }

    // Horizon line & quarter meridians
    final gridPaint = Paint()
      ..color = MazphereColors.electricCyan.withValues(alpha: 0.18)
      ..strokeWidth = 0.7;
    canvas.drawLine(
      Offset(0, size.height * 0.5),
      Offset(size.width, size.height * 0.5),
      gridPaint,
    );
    for (var i = 1; i < 4; i++) {
      final x = size.width * (i / 4);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }

    Offset toMap(double yawDeg, double pitchDeg) {
      final signedYaw = OrientationMath.signedAngularDeltaDeg(0.0, yawDeg);
      final x = ((signedYaw + 180.0) / 360.0) * size.width;
      final y = ((90.0 - pitchDeg) / 180.0) * size.height;
      return Offset(x.clamp(0.0, size.width), y.clamp(0.0, size.height));
    }

    // Target markers across the entire 360°×180° sphere
    final dotR = compact ? 2.2 : 5.0;
    for (final t in targets) {
      final pos = toMap(t.targetYawDeg, t.targetPitchDeg);
      final done = capturedTargetIds.contains(t.id);
      final isActive = t.id == activeTarget.id;
      if (done) {
        canvas.drawCircle(
          pos,
          dotR,
          Paint()..color = MazphereColors.success,
        );
      } else if (isActive) {
        canvas.drawCircle(
          pos,
          dotR * 1.6,
          Paint()..color = MazphereColors.electricCyan.withValues(alpha: 0.3),
        );
        canvas.drawCircle(
          pos,
          dotR,
          Paint()..color = MazphereColors.electricCyan,
        );
      } else {
        canvas.drawCircle(
          pos,
          dotR * 0.9,
          Paint()
            ..color = MazphereColors.electricCyan.withValues(alpha: 0.55)
            ..style = PaintingStyle.stroke
            ..strokeWidth = compact ? 0.8 : 1.3,
        );
      }
    }

    // Live camera footprint box on the 360° sphere
    final camCenter = toMap(currentYawDeg, currentPitchDeg);
    final boxW = (cameraHFovDeg / 360.0) * size.width;
    final boxH = (cameraVFovDeg / 180.0) * size.height;
    canvas.drawRect(
      Rect.fromCenter(center: camCenter, width: boxW, height: boxH),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = compact ? 1.0 : 1.6,
    );
  }

  @override
  bool shouldRepaint(covariant _FullEquirectangularMapPainter oldDelegate) {
    return oldDelegate.sphereImage != sphereImage ||
        oldDelegate.currentYawDeg != currentYawDeg ||
        oldDelegate.currentPitchDeg != currentPitchDeg ||
        oldDelegate.capturedTargetIds.length != capturedTargetIds.length ||
        oldDelegate.activeTarget.id != activeTarget.id;
  }
}
