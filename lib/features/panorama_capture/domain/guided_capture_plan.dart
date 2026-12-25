import '../../../core/constants/app_constants.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/utils/orientation_math.dart';

/// Live alignment evaluation between the current phone orientation and active target.
class AlignmentGuidance {
  const AlignmentGuidance({
    required this.target,
    required this.deltaYawDeg,
    required this.deltaPitchDeg,
    required this.angularDistanceDeg,
    required this.rollDeg,
    required this.isAligned,
    required this.isRollLevel,
    required this.instruction,
  });

  final CaptureTarget target;
  final double deltaYawDeg;
  final double deltaPitchDeg;
  final double angularDistanceDeg;
  final double rollDeg;
  final bool isAligned;
  final bool isRollLevel;
  final String instruction;
}

/// Deterministic spherical capture sequence generator and overlap analyzer.
class GuidedCapturePlan {
  GuidedCapturePlan._({
    required this.mode,
    required this.targets,
    required this.nominalHorizontalOverlapRatio,
    required this.nominalVerticalOverlapRatio,
  });

  final CaptureMode mode;
  final List<CaptureTarget> targets;
  final double nominalHorizontalOverlapRatio;
  final double nominalVerticalOverlapRatio;

  int get totalTargets => targets.length;

  /// Builds the capture plan for [mode].
  factory GuidedCapturePlan.forMode(
    CaptureMode mode, {
    double horizontalFovDeg = AppConstants.defaultHorizontalFovDeg,
    double verticalFovDeg = AppConstants.defaultVerticalFovDeg,
  }) {
    final targets = <CaptureTarget>[];
    var idx = 0;

    switch (mode) {
      case CaptureMode.wideArc180:
        // 6 frames at 30° steps across 150° centers => ~204° total span (>180°).
        const stepDeg = 30.0;
        for (var i = 0; i < 6; i++) {
          final yaw = OrientationMath.normalizeYawDeg(i * stepDeg);
          targets.add(
            CaptureTarget(
              id: 'eq_${i + 1}',
              index: idx++,
              row: CaptureRow.equator,
              targetYawDeg: yaw,
              targetPitchDeg: 0.0,
              toleranceDeg: 9.0,
            ),
          );
        }
        return GuidedCapturePlan._(
          mode: mode,
          targets: targets,
          nominalHorizontalOverlapRatio: OrientationMath.computeOverlapRatio(
            fovDeg: horizontalFovDeg,
            stepDeg: stepDeg,
          ),
          nominalVerticalOverlapRatio: 0.0,
        );

      case CaptureMode.horizontalRing360:
        // 12 frames at 30° intervals along the horizon (0°..330°).
        const stepDeg = 30.0;
        for (var i = 0; i < 12; i++) {
          final yaw = OrientationMath.normalizeYawDeg(i * stepDeg);
          targets.add(
            CaptureTarget(
              id: 'eq_${i + 1}',
              index: idx++,
              row: CaptureRow.equator,
              targetYawDeg: yaw,
              targetPitchDeg: 0.0,
              toleranceDeg: 9.0,
            ),
          );
        }
        return GuidedCapturePlan._(
          mode: mode,
          targets: targets,
          nominalHorizontalOverlapRatio: OrientationMath.computeOverlapRatio(
            fovDeg: horizontalFovDeg,
            stepDeg: stepDeg,
          ),
          nominalVerticalOverlapRatio: 0.0,
        );

      case CaptureMode.multiRowSphere:
        // Row 1: Equator (pitch 0°), 12 frames every 30°
        for (var i = 0; i < 12; i++) {
          targets.add(
            CaptureTarget(
              id: 'eq_${i + 1}',
              index: idx++,
              row: CaptureRow.equator,
              targetYawDeg: OrientationMath.normalizeYawDeg(i * 30.0),
              targetPitchDeg: 0.0,
              toleranceDeg: 9.0,
            ),
          );
        }
        // Row 2: Upper ring (pitch +45°), 6 frames every 60° (effective arc ~42°)
        for (var i = 0; i < 6; i++) {
          targets.add(
            CaptureTarget(
              id: 'up_${i + 1}',
              index: idx++,
              row: CaptureRow.upper,
              targetYawDeg: OrientationMath.normalizeYawDeg(i * 60.0),
              targetPitchDeg: 45.0,
              toleranceDeg: 10.0,
            ),
          );
        }
        // Row 3: Lower ring (pitch -45°), 6 frames staggered at 30° + i*60°
        for (var i = 0; i < 6; i++) {
          targets.add(
            CaptureTarget(
              id: 'lo_${i + 1}',
              index: idx++,
              row: CaptureRow.lower,
              targetYawDeg: OrientationMath.normalizeYawDeg(30.0 + i * 60.0),
              targetPitchDeg: -45.0,
              toleranceDeg: 10.0,
            ),
          );
        }
        // Zenith (+85°) & Nadir (-85°) pole caps
        targets.add(
          CaptureTarget(
            id: 'zenith_1',
            index: idx++,
            row: CaptureRow.zenith,
            targetYawDeg: 0.0,
            targetPitchDeg: 85.0,
            toleranceDeg: 14.0,
          ),
        );
        targets.add(
          CaptureTarget(
            id: 'nadir_1',
            index: idx++,
            row: CaptureRow.nadir,
            targetYawDeg: 0.0,
            targetPitchDeg: -85.0,
            toleranceDeg: 14.0,
          ),
        );

        return GuidedCapturePlan._(
          mode: mode,
          targets: targets,
          nominalHorizontalOverlapRatio: OrientationMath.computeOverlapRatio(
            fovDeg: horizontalFovDeg,
            stepDeg: 30.0,
          ),
          nominalVerticalOverlapRatio: OrientationMath.computeOverlapRatio(
            fovDeg: verticalFovDeg,
            stepDeg: 45.0,
          ),
        );
    }
  }

  /// Evaluates alignment of live phone orientation against [target].
  static AlignmentGuidance evaluateAlignment({
    required CaptureTarget target,
    required double currentYawDeg,
    required double currentPitchDeg,
    required double currentRollDeg,
  }) {
    final deltaYaw = OrientationMath.signedAngularDeltaDeg(
      currentYawDeg,
      target.targetYawDeg,
    );
    final deltaPitch = target.targetPitchDeg - currentPitchDeg;
    final angularDistance = OrientationMath.sphericalAngularDistanceDeg(
      yaw1Deg: currentYawDeg,
      pitch1Deg: currentPitchDeg,
      yaw2Deg: target.targetYawDeg,
      pitch2Deg: target.targetPitchDeg,
    );

    final isPole =
        target.row == CaptureRow.zenith || target.row == CaptureRow.nadir;
    final isRollLevel = isPole || currentRollDeg.abs() <= 12.0;
    final isAligned = angularDistance <= target.toleranceDeg && isRollLevel;

    final instruction = _buildInstruction(
      target: target,
      deltaYaw: deltaYaw,
      deltaPitch: deltaPitch,
      rollDeg: currentRollDeg,
      isAligned: isAligned,
      isRollLevel: isRollLevel,
      isPole: isPole,
    );

    return AlignmentGuidance(
      target: target,
      deltaYawDeg: deltaYaw,
      deltaPitchDeg: deltaPitch,
      angularDistanceDeg: angularDistance,
      rollDeg: currentRollDeg,
      isAligned: isAligned,
      isRollLevel: isRollLevel,
      instruction: instruction,
    );
  }

  static String _buildInstruction({
    required CaptureTarget target,
    required double deltaYaw,
    required double deltaPitch,
    required double rollDeg,
    required bool isAligned,
    required bool isRollLevel,
    required bool isPole,
  }) {
    if (isAligned) {
      return 'Target locked — hold steady & capture';
    }
    if (!isRollLevel && deltaPitch.abs() < 15 && deltaYaw.abs() < 15) {
      return rollDeg > 0
          ? 'Tilt phone slightly left to level horizon'
          : 'Tilt phone slightly right to level horizon';
    }
    if (isPole || deltaPitch.abs() > 14.0) {
      if (deltaPitch > 0) {
        return 'Tilt up ${deltaPitch.abs().round()}° toward ${target.row.label}';
      } else {
        return 'Tilt down ${deltaPitch.abs().round()}° toward ${target.row.label}';
      }
    }
    if (deltaYaw.abs() > target.toleranceDeg) {
      return deltaYaw > 0
          ? 'Rotate right ${deltaYaw.abs().round()}°'
          : 'Rotate left ${deltaYaw.abs().round()}°';
    }
    return deltaPitch > 0
        ? 'Adjust slightly up (${deltaPitch.abs().round()}°)'
        : 'Adjust slightly down (${deltaPitch.abs().round()}°)';
  }
}
