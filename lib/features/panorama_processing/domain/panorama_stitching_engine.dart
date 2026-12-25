import 'stitching_models.dart';

/// Modular stitching engine abstraction supporting Android native OpenCV,
/// pure-Dart spherical fallback/testing, and future iOS native Metal/OpenCV.
abstract class PanoramaStitchingEngine {
  String get engineId;

  Future<bool> isAvailable();

  Future<RawStitchOutput> stitch(
    StitchingRequest request, {
    void Function(StitchingProgress progress)? onProgress,
  });
}
