/// Environment capture profiles for adaptive angular spacing & indoor guidance.
///
/// All angular step values are documented experimental starting points
/// centralized here rather than hardcoded across UI or planner logic.
enum CaptureEnvironmentProfile {
  smallIndoor('small_indoor', 'Small Indoor'),
  largeIndoor('large_indoor', 'Large Indoor'),
  outdoor('outdoor', 'Outdoor');

  const CaptureEnvironmentProfile(this.id, this.label);

  final String id;
  final String label;

  static CaptureEnvironmentProfile fromId(String? id) {
    return CaptureEnvironmentProfile.values.firstWhere(
      (p) => p.id == id,
      orElse: () => CaptureEnvironmentProfile.largeIndoor,
    );
  }
}

/// Centralized, configurable parameters controlling angular capture density,
/// multi-row geometry, stability gating, and parallax guidance for a profile.
class CaptureProfileConfig {
  const CaptureProfileConfig({
    required this.profile,
    required this.subtitle,
    required this.targetEnvironments,
    required this.horizontalStepDeg,
    required this.recommendedStepRangeDeg,
    required this.minTargetOverlapRatio,
    required this.verticalStepDeg,
    required this.elevationRowsDeg,
    required this.includeZenith,
    required this.includeNadir,
    required this.alignmentToleranceDeg,
    required this.maxStableAngularVelocityDegPerSec,
    required this.autoCaptureDwellMs,
    required this.autoLockExposureOnFirstShot,
    required this.showStrongParallaxWarning,
    required this.parallaxGuidanceTips,
  });

  final CaptureEnvironmentProfile profile;
  final String subtitle;
  final String targetEnvironments;

  /// Nominal horizontal angular step in degrees (experimental starting point).
  final double horizontalStepDeg;

  /// Experimental valid range `(minDeg, maxDeg)` for user/test tuning.
  final (double, double) recommendedStepRangeDeg;

  /// Minimum target horizontal overlap ratio (0..1) maintained even if a device
  /// has a narrower calibrated camera FOV than the 54° nominal fallback.
  final double minTargetOverlapRatio;

  /// Nominal vertical elevation spacing between capture rows.
  final double verticalStepDeg;

  /// Non-polar elevation rows (degrees) used in `multiRowSphere` mode.
  final List<double> elevationRowsDeg;

  final bool includeZenith;
  final bool includeNadir;
  final double alignmentToleranceDeg;

  /// Maximum angular speed (deg/s) considered steady enough for auto-capture.
  final double maxStableAngularVelocityDegPerSec;

  /// Continuous alignment + stability dwell time (ms) before auto-capture fires.
  final int autoCaptureDwellMs;

  /// Whether AE/AF should auto-lock after shot #1 (disabled by default in small
  /// indoor rooms with high window-to-shadow dynamic range to avoid black walls).
  final bool autoLockExposureOnFirstShot;

  final bool showStrongParallaxWarning;
  final List<String> parallaxGuidanceTips;

  CaptureProfileConfig copyWith({
    double? horizontalStepDeg,
    double? verticalStepDeg,
    List<double>? elevationRowsDeg,
    bool? includeZenith,
    bool? includeNadir,
    double? minTargetOverlapRatio,
    double? alignmentToleranceDeg,
    double? maxStableAngularVelocityDegPerSec,
    int? autoCaptureDwellMs,
    bool? autoLockExposureOnFirstShot,
  }) {
    return CaptureProfileConfig(
      profile: profile,
      subtitle: subtitle,
      targetEnvironments: targetEnvironments,
      horizontalStepDeg: horizontalStepDeg ?? this.horizontalStepDeg,
      recommendedStepRangeDeg: recommendedStepRangeDeg,
      minTargetOverlapRatio:
          minTargetOverlapRatio ?? this.minTargetOverlapRatio,
      verticalStepDeg: verticalStepDeg ?? this.verticalStepDeg,
      elevationRowsDeg: elevationRowsDeg ?? this.elevationRowsDeg,
      includeZenith: includeZenith ?? this.includeZenith,
      includeNadir: includeNadir ?? this.includeNadir,
      alignmentToleranceDeg:
          alignmentToleranceDeg ?? this.alignmentToleranceDeg,
      maxStableAngularVelocityDegPerSec: maxStableAngularVelocityDegPerSec ??
          this.maxStableAngularVelocityDegPerSec,
      autoCaptureDwellMs: autoCaptureDwellMs ?? this.autoCaptureDwellMs,
      autoLockExposureOnFirstShot:
          autoLockExposureOnFirstShot ?? this.autoLockExposureOnFirstShot,
      showStrongParallaxWarning: showStrongParallaxWarning,
      parallaxGuidanceTips: parallaxGuidanceTips,
    );
  }
}

/// Centralized catalog of Milestone 1.1 experimental capture profiles.
abstract final class CaptureProfileCatalog {
  static const CaptureProfileConfig smallIndoor = CaptureProfileConfig(
    profile: CaptureEnvironmentProfile.smallIndoor,
    subtitle: '20° step · ~63% overlap (experimental)',
    targetEnvironments: 'Small bedrooms, bathrooms, compact offices (~2×3 m)',
    horizontalStepDeg: 20.0,
    recommendedStepRangeDeg: (19.0, 22.0),
    minTargetOverlapRatio: 0.59,
    verticalStepDeg: 38.0,
    elevationRowsDeg: [0.0, 38.0, -38.0],
    includeZenith: true,
    includeNadir: true,
    alignmentToleranceDeg: 7.5,
    maxStableAngularVelocityDegPerSec: 12.0,
    autoCaptureDwellMs: 850,
    autoLockExposureOnFirstShot: false,
    showStrongParallaxWarning: true,
    parallaxGuidanceTips: [
      'Rotate around the phone camera lens (optical center), not your body.',
      'Keep the phone at one fixed spot in space — avoid stepping sideways.',
      'Pause briefly before each shot so hand tremor settles.',
      'Avoid moving people, pets, or swaying curtains during capture.',
      'Note: denser overlap improves feature continuity but cannot fully eliminate close-range parallax if the phone translates sideways.',
    ],
  );

  static const CaptureProfileConfig largeIndoor = CaptureProfileConfig(
    profile: CaptureEnvironmentProfile.largeIndoor,
    subtitle: '24° step · ~56% overlap (experimental)',
    targetEnvironments: 'Living rooms, conference rooms, offices, large halls',
    horizontalStepDeg: 24.0,
    recommendedStepRangeDeg: (22.0, 27.0),
    minTargetOverlapRatio: 0.50,
    verticalStepDeg: 42.0,
    elevationRowsDeg: [0.0, 42.0, -42.0],
    includeZenith: true,
    includeNadir: true,
    alignmentToleranceDeg: 8.5,
    maxStableAngularVelocityDegPerSec: 15.0,
    autoCaptureDwellMs: 700,
    autoLockExposureOnFirstShot: true,
    showStrongParallaxWarning: false,
    parallaxGuidanceTips: [
      'Keep your feet planted and pivot smoothly around the camera lens.',
      'Pause momentarily on each Cyan target marker before capturing.',
      'Watch out for nearby chairs, tables, or foreground edges (<1.5 m).',
    ],
  );

  static const CaptureProfileConfig outdoor = CaptureProfileConfig(
    profile: CaptureEnvironmentProfile.outdoor,
    subtitle: '28° step · ~48% overlap (experimental)',
    targetEnvironments: 'Gardens, open fields, landscapes, outdoor spaces',
    horizontalStepDeg: 28.0,
    recommendedStepRangeDeg: (25.0, 30.0),
    minTargetOverlapRatio: 0.44,
    verticalStepDeg: 45.0,
    elevationRowsDeg: [0.0, 45.0, -45.0],
    includeZenith: true,
    includeNadir: true,
    alignmentToleranceDeg: 9.5,
    maxStableAngularVelocityDegPerSec: 18.0,
    autoCaptureDwellMs: 650,
    autoLockExposureOnFirstShot: true,
    showStrongParallaxWarning: false,
    parallaxGuidanceTips: [
      'Maintain level horizon roll and steady rotation around the camera.',
      'Avoid pointing directly into harsh sun flare on frame #1 before exposure stabilizes.',
    ],
  );

  static const List<CaptureProfileConfig> all = [
    smallIndoor,
    largeIndoor,
    outdoor,
  ];

  static CaptureProfileConfig forProfile(CaptureEnvironmentProfile profile) {
    return switch (profile) {
      CaptureEnvironmentProfile.smallIndoor => smallIndoor,
      CaptureEnvironmentProfile.largeIndoor => largeIndoor,
      CaptureEnvironmentProfile.outdoor => outdoor,
    };
  }
}
