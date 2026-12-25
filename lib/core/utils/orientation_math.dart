import 'dart:math' as math;

/// Spherical orientation math for guided 360° capture and overlap validation.
abstract final class OrientationMath {
  static const double degToRad = math.pi / 180.0;
  static const double radToDeg = 180.0 / math.pi;

  /// Normalizes yaw angle to [0, 360).
  static double normalizeYawDeg(double yawDeg) {
    final mod = yawDeg % 360.0;
    return mod < 0 ? mod + 360.0 : mod;
  }

  /// Clamps pitch angle to [-90, +90] degrees.
  static double clampPitchDeg(double pitchDeg) {
    return pitchDeg.clamp(-90.0, 90.0);
  }

  /// Signed shortest angular difference from [fromDeg] to [toDeg] in [-180, 180].
  static double signedAngularDeltaDeg(double fromDeg, double toDeg) {
    var diff = (toDeg - fromDeg) % 360.0;
    if (diff > 180.0) diff -= 360.0;
    if (diff < -180.0) diff += 360.0;
    return diff;
  }

  /// Great-circle angular separation (degrees) between two (yaw, pitch) directions.
  /// Remains well-defined near zenith (+90°) and nadir (-90°) poles.
  static double sphericalAngularDistanceDeg({
    required double yaw1Deg,
    required double pitch1Deg,
    required double yaw2Deg,
    required double pitch2Deg,
  }) {
    final y1 = yaw1Deg * degToRad;
    final p1 = pitch1Deg * degToRad;
    final y2 = yaw2Deg * degToRad;
    final p2 = pitch2Deg * degToRad;

    final x1 = math.cos(p1) * math.sin(y1);
    final z1 = math.cos(p1) * math.cos(y1);
    final u1 = math.sin(p1);

    final x2 = math.cos(p2) * math.sin(y2);
    final z2 = math.cos(p2) * math.cos(y2);
    final u2 = math.sin(p2);

    final dot = (x1 * x2 + u1 * u2 + z1 * z2).clamp(-1.0, 1.0);
    return math.acos(dot) * radToDeg;
  }

  /// Computes effective overlap ratio (0..1) between two consecutive frames
  /// separated by [stepDeg] for a camera field-of-view [fovDeg].
  static double computeOverlapRatio({
    required double fovDeg,
    required double stepDeg,
  }) {
    if (fovDeg <= 0) return 0.0;
    return (1.0 - (stepDeg.abs() / fovDeg)).clamp(0.0, 1.0);
  }

  /// Computes horizontal yaw step for a ring at latitude [pitchDeg] so physical
  /// image overlap along the ring stays close to [targetOverlapRatio].
  static int recommendedFramesForRing({
    required double horizontalFovDeg,
    required double pitchDeg,
    double targetOverlapRatio = 0.35,
  }) {
    final cosLat = math.cos(pitchDeg.abs() * degToRad);
    if (cosLat < 0.2) return 1; // Zenith / Nadir pole cap.
    final effectiveStep = horizontalFovDeg * (1.0 - targetOverlapRatio);
    if (effectiveStep <= 0) return 12;
    final circumferenceDeg = 360.0 * cosLat;
    return math.max(4, (circumferenceDeg / effectiveStep).ceil());
  }
}
