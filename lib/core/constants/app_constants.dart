/// Core constants for MAZPHERE Milestone 1.
abstract final class AppConstants {
  static const String appName = 'MAZPHERE';
  static const String appTagline = '360° Photo Sphere Studio';
  static const String milestoneLabel = 'Milestone 1.1 · Adaptive 360° Studio';

  // Native platform channel identifiers (Android Kotlin / future iOS Swift).
  static const String stitcherMethodChannel = 'com.mazphere.app/stitcher';
  static const String stitcherProgressChannel =
      'com.mazphere.app/stitcher_progress';

  // Local storage directory names (isolated inside app documents directory).
  static const String rootStorageDir = 'mazphere_data';
  static const String sessionsDir = 'sessions';
  static const String rawFramesSubdir = 'raw';
  static const String panoramasDir = 'panoramas';
  static const String tempWorkDir = 'temp_processing';
  static const String sessionManifestFilename = 'session.json';
  static const String panoramaMetadataFilename = 'metadata.json';

  // Camera & guided capture defaults (typical smartphone main lens, portrait).
  static const double defaultHorizontalFovDeg = 54.0;
  static const double defaultVerticalFovDeg = 68.0;
  static const double recommendedOverlapRatio = 0.35;
  static const int minSourceImagesForStitching = 2;
  static const int minImageDimensionPx = 128;

  // Equirectangular validation thresholds.
  static const double targetEquirectangularAspect = 2.0;
  static const double aspectRatioTolerance = 0.015;
  static const double fullSphereMinHorizontalDeg = 350.0;
  static const double fullSphereMinVerticalDeg = 165.0;
  static const double fullSphereMaxMissingAreaRatio = 0.05;
  static const double horizontal360MinHorizontalDeg = 345.0;
  static const double maxWraparoundMeanEdgeDiff = 30.0;

  // Default equirectangular canvas width for mobile processing (4096x2048 max).
  static const int defaultEquirectangularWidth = 2048;
  static const int defaultEquirectangularHeight = 1024;
  static const int maxWorkingFrameLongEdge = 1280;
}
