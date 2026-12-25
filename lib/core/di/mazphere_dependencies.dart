import '../../features/camera/data/camera_service.dart';
import '../../features/camera/data/permission_service.dart';
import '../../features/camera/domain/camera_repository.dart';
import '../../features/gallery/data/local_storage_service.dart';
import '../../features/gallery/domain/storage_repository.dart';
import '../../features/panorama_capture/data/orientation_sensor_service.dart';
import '../../features/panorama_processing/data/android_opencv_stitching_engine.dart';
import '../../features/panorama_processing/data/dart_spherical_stitching_engine.dart';
import '../../features/panorama_processing/data/stitching_coordinator.dart';
import '../../features/panorama_processing/domain/equirectangular_validator.dart';

/// Explicit dependency container keeping modules decoupled and easily injectable in tests.
class MazphereDependencies {
  MazphereDependencies({
    required this.storageRepository,
    required this.permissionGateway,
    required this.cameraGatewayFactory,
    required this.orientationGatewayFactory,
    required this.stitchingCoordinator,
  });

  factory MazphereDependencies.production() {
    final storage = LocalStorageService();
    final primaryEngine = AndroidOpenCvStitchingEngine();
    const fallbackEngine = DartSphericalStitchingEngine();
    final coordinator = StitchingCoordinator(
      storageRepository: storage,
      primaryEngine: primaryEngine,
      fallbackEngine: fallbackEngine,
      validator: const EquirectangularValidator(),
    );

    return MazphereDependencies(
      storageRepository: storage,
      permissionGateway: PermissionService(),
      cameraGatewayFactory: FlutterCameraService.new,
      orientationGatewayFactory: SensorsPlusOrientationService.new,
      stitchingCoordinator: coordinator,
    );
  }

  final StorageRepository storageRepository;
  final CameraPermissionGateway permissionGateway;
  final CameraGateway Function() cameraGatewayFactory;
  final OrientationSensorGateway Function() orientationGatewayFactory;
  final StitchingCoordinator stitchingCoordinator;
}
