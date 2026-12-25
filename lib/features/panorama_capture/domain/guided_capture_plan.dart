import 'dart:math' as math;

import '../../../core/models/camera_calibration.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/models/capture_profile.dart';
import '../../../core/utils/orientation_math.dart';

/// Live alignment evaluation between the current phone orientation and active target.
class AlignmentGuidance {
  const AlignmentGuidance({
    required this.target,
    required this.deltaYawDeg,
    required this.deltaPitchDeg,
    required this.angularDistanceDeg,
    required this.rollDeg,
    required this.angularVelocityDegPerSec,
    required this.isAligned,
    required this.isRollLevel,
    required this.isSteady,
    required this.instruction,
  });

  final CaptureTarget target;
  final double deltaYawDeg;
  final double deltaPitchDeg;
  final double angularDistanceDeg;
  final double rollDeg;
  final double angularVelocityDegPerSec;
  final bool isAligned;
  final bool isRollLevel;
  final bool isSteady;
  final String instruction;

  bool get isReadyForAutoCapture => isAligned && isRollLevel && isSteady;
}

/// Dynamic, profile-adaptive spherical capture planner.
///
/// Target counts are calculated dynamically from the selected capture profile's
/// angular spacing and the device's actual calibrated camera FOV (when available),
/// ensuring target overlap stays aligned with the profile's requirements without
/// scattering hardcoded target counts.
class GuidedCapturePlan {
  GuidedCapturePlan._({
    required this.mode,
    required this.profileConfig,
    required this.calibration,
    required this.targets,
    required this.effectiveHorizontalStepDeg,
    required this.effectiveVerticalStepDeg,
    required this.nominalHorizontalOverlapRatio,
    required this.nominalVerticalOverlapRatio,
  });

  final CaptureMode mode;
  final CaptureProfileConfig profileConfig;
  final CameraCalibrationInfo calibration;
  final List<CaptureTarget> targets;
  final double effectiveHorizontalStepDeg;
  final double effectiveVerticalStepDeg;
  final double nominalHorizontalOverlapRatio;
  final double nominalVerticalOverlapRatio;

  int get totalTargets => targets.length;

  /// Builds a dynamic capture plan for [mode], [profileConfig], and [calibration].
  factory GuidedCapturePlan.forMode(
    CaptureMode mode, {
    CaptureProfileConfig? profileConfig,
    CameraCalibrationInfo? calibration,
    double? horizontalFovDeg,
    double? verticalFovDeg,
  }) {
    final profile = profileConfig ?? CaptureProfileCatalog.largeIndoor;
    final cal = calibration ??
        (horizontalFovDeg != null || verticalFovDeg != null
            ? CameraCalibrationInfo(
                portraitHorizontalFovDeg: horizontalFovDeg ?? 54.0,
                portraitVerticalFovDeg: verticalFovDeg ?? 68.0,
                isHardwareCalibrated: false,
                source: 'explicit_override',
              )
            : CameraCalibrationInfo.fallback());

    final hFov = horizontalFovDeg ?? cal.portraitHorizontalFovDeg;
    final vFov = verticalFovDeg ?? cal.portraitVerticalFovDeg;

    // Respect both the profile's experimental step AND the profile's minimum
    // overlap ratio if the real device has a narrower lens FOV.
    final maxStepForOverlap =
        (hFov * (1.0 - profile.minTargetOverlapRatio)).clamp(12.0, 36.0);
    final desiredHorizStep =
        math.min(profile.horizontalStepDeg, maxStepForOverlap).clamp(12.0, 36.0);

    final targets = <CaptureTarget>[];
    var idx = 0;

    switch (mode) {
      case CaptureMode.wideArc180:
        final steps = math.max(3, (180.0 / desiredHorizStep).ceil());
        final actualStep = 180.0 / steps;
        for (var i = 0; i <= steps; i++) {
          final yaw = OrientationMath.normalizeYawDeg(i * actualStep);
          targets.add(
            CaptureTarget(
              id: 'eq_${i + 1}',
              index: idx++,
              row: CaptureRow.equator,
              targetYawDeg: yaw,
              targetPitchDeg: 0.0,
              toleranceDeg: profile.alignmentToleranceDeg,
            ),
          );
        }
        return GuidedCapturePlan._(
          mode: mode,
          profileConfig: profile,
          calibration: cal,
          targets: targets,
          effectiveHorizontalStepDeg: actualStep,
          effectiveVerticalStepDeg: 0.0,
          nominalHorizontalOverlapRatio: OrientationMath.computeOverlapRatio(
            fovDeg: hFov,
            stepDeg: actualStep,
          ),
          nominalVerticalOverlapRatio: 0.0,
        );

      case CaptureMode.horizontalRing360:
        // Dynamic ring target count: N = ceil(360 / angularStep)
        final ringCount = math.max(6, (360.0 / desiredHorizStep).ceil());
        final actualStep = 360.0 / ringCount;
        for (var i = 0; i < ringCount; i++) {
          final yaw = OrientationMath.normalizeYawDeg(i * actualStep);
          targets.add(
            CaptureTarget(
              id: 'eq_${i + 1}',
              index: idx++,
              row: CaptureRow.equator,
              targetYawDeg: yaw,
              targetPitchDeg: 0.0,
              toleranceDeg: profile.alignmentToleranceDeg,
            ),
          );
        }
        return GuidedCapturePlan._(
          mode: mode,
          profileConfig: profile,
          calibration: cal,
          targets: targets,
          effectiveHorizontalStepDeg: actualStep,
          effectiveVerticalStepDeg: 0.0,
          nominalHorizontalOverlapRatio: OrientationMath.computeOverlapRatio(
            fovDeg: hFov,
            stepDeg: actualStep,
          ),
          nominalVerticalOverlapRatio: 0.0,
        );

      case CaptureMode.multiRowSphere:
        final eqCount = math.max(8, (360.0 / desiredHorizStep).ceil());
        final eqStep = 360.0 / eqCount;

        // Build all configured elevation rows (equator first, then upper, then lower).
        final orderedRows = <double>[
          0.0,
          ...profile.elevationRowsDeg.where((e) => e > 0.5),
          ...profile.elevationRowsDeg.where((e) => e < -0.5),
        ];

        for (final pitchDeg in orderedRows) {
          final cosLat = math.cos(pitchDeg.abs() * OrientationMath.degToRad);
          final rowCount = pitchDeg.abs() < 1.0
              ? eqCount
              : math.max(6, ((360.0 * cosLat) / desiredHorizStep).ceil());
          final rowStep = 360.0 / rowCount;
          // Stagger lower rows by half a step to avoid stacking vertical seams.
          final stagger = pitchDeg < -0.5 ? rowStep * 0.5 : 0.0;
          final rowEnum = pitchDeg.abs() < 1.0
              ? CaptureRow.equator
              : (pitchDeg > 0 ? CaptureRow.upper : CaptureRow.lower);
          final prefix = pitchDeg.abs() < 1.0
              ? 'eq'
              : (pitchDeg > 0 ? 'up_${pitchDeg.round()}' : 'lo_${pitchDeg.abs().round()}');

          for (var i = 0; i < rowCount; i++) {
            targets.add(
              CaptureTarget(
                id: '${prefix}_${i + 1}',
                index: idx++,
                row: rowEnum,
                targetYawDeg:
                    OrientationMath.normalizeYawDeg(stagger + i * rowStep),
                targetPitchDeg: pitchDeg,
                toleranceDeg: pitchDeg.abs() < 1.0
                    ? profile.alignmentToleranceDeg
                    : profile.alignmentToleranceDeg + 1.5,
              ),
            );
          }
        }

        if (profile.includeZenith) {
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
        }
        if (profile.includeNadir) {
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
        }

        return GuidedCapturePlan._(
          mode: mode,
          profileConfig: profile,
          calibration: cal,
          targets: targets,
          effectiveHorizontalStepDeg: eqStep,
          effectiveVerticalStepDeg: profile.verticalStepDeg,
          nominalHorizontalOverlapRatio: OrientationMath.computeOverlapRatio(
            fovDeg: hFov,
            stepDeg: eqStep,
          ),
          nominalVerticalOverlapRatio: OrientationMath.computeOverlapRatio(
            fovDeg: vFov,
            stepDeg: profile.verticalStepDeg,
          ),
        );
    }
  }

  /// Evaluates alignment and physical stability of live phone orientation against [target].
  static AlignmentGuidance evaluateAlignment({
    required CaptureTarget target,
    required double currentYawDeg,
    required double currentPitchDeg,
    required double currentRollDeg,
    double angularVelocityDegPerSec = 0.0,
    double maxStableVelocityDegPerSec = 15.0,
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
    final isSteady = angularVelocityDegPerSec <= maxStableVelocityDegPerSec;

    final instruction = _buildInstruction(
      target: target,
      deltaYaw: deltaYaw,
      deltaPitch: deltaPitch,
      rollDeg: currentRollDeg,
      isAligned: isAligned,
      isRollLevel: isRollLevel,
      isSteady: isSteady,
      isPole: isPole,
    );

    return AlignmentGuidance(
      target: target,
      deltaYawDeg: deltaYaw,
      deltaPitchDeg: deltaPitch,
      angularDistanceDeg: angularDistance,
      rollDeg: currentRollDeg,
      angularVelocityDegPerSec: angularVelocityDegPerSec,
      isAligned: isAligned,
      isRollLevel: isRollLevel,
      isSteady: isSteady,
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
    required bool isSteady,
    required bool isPole,
  }) {
    if (isAligned && !isSteady) {
      return 'Hold phone still — wait for motion to settle';
    }
    if (isAligned) {
      return 'Target locked & steady — ready to capture';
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
          ? 'Rotate right ${deltaYaw.abs().round()}° (pivot around lens)'
          : 'Rotate left ${deltaYaw.abs().round()}° (pivot around lens)';
    }
    return deltaPitch > 0
        ? 'Adjust slightly up (${deltaPitch.abs().round()}°)'
        : 'Adjust slightly down (${deltaPitch.abs().round()}°)';
  }
}
