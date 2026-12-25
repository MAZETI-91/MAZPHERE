# MAZPHERE Architecture — Milestone 1

## 1. Modular Separation of Concerns

MAZPHERE enforces clean feature-first boundaries so UI, domain state, hardware gateways, and native image processing remain independently testable and extensible to iOS:

| Module | Responsibility | Testability |
| :--- | :--- | :--- |
| `lib/core/` | Theme (`MazphereColors`, `MazphereTheme`), constants, typed `AppFailure` hierarchy, immutable data models (`CaptureSession`, `CapturedFrame`, `PanoramaMetadata`, `EquirectangularValidation`), `OrientationMath`, `FileNamingUtils`, `ImageValidationUtils`, and `MazphereDependencies`. | 100% pure Dart unit-testable. |
| `lib/features/camera/` | `CameraPermissionGateway` (`permission_handler`) and `CameraGateway` (`camera` / Android CameraX), plus `CameraViewModel` and `CameraScreen`. | Hardware gateways abstracted behind interfaces; tested with deterministic fakes. |
| `lib/features/panorama_capture/` | `OrientationSensorGateway` (`sensors_plus` complementary gyro/accel filter), `GuidedCapturePlan` (`wideArc180`, `horizontalRing360`, `multiRowSphere`), `GuidedCaptureController`, and `PanoramaCaptureScreen` HUD. | Spherical alignment, wraparound math, and target state machine unit-tested. |
| `lib/features/panorama_processing/` | `PanoramaStitchingEngine` abstraction with two real implementations (`AndroidOpenCvStitchingEngine` over MethodChannel + `DartSphericalStitchingEngine` pure-Dart mirror), `EquirectangularValidator`, `StitchingCoordinator`, and `ProcessingScreen`. | Full end-to-end stitching verified on synthetic 360° projections + Kotlin JVM math tests. |
| `lib/features/gallery/` | `StorageRepository` / `LocalStorageService`, `HomeController`, `HomeScreen`, and `PanoramaResultScreen`. | Isolated temp-directory file integrity, naming, and crash recovery tests. |
| `lib/shared/` | Minimal brand widgets (`MazphereBrandMark`, `MazphereStatusBadge`, `MazphereMetricTile`, `MazphereErrorState`). | Verified via Flutter widget tests. |

## 2. Flutter ↔ Native Android Platform Contract

- **MethodChannel:** `com.mazphere.app/stitcher`
  - `checkEngineReady()` → `{ ready: bool, engine: String, openCvLoaded: bool }`
  - `stitchPanorama({ imagePaths, equirectangularOutputPath, croppedOutputPath, equirectangularWidth, maxWorkingLongEdge, priorHorizontalFovDeg })` → runs off-UI-thread via Kotlin `CoroutineScope(SupervisorJob() + Dispatchers.Default)` and returns structured status (`success` | `partial` | `failed`), dimensions, coverage angles, blank-area ratio, wraparound seam delta, and diagnostic metrics.
- **EventChannel:** `com.mazphere.app/stitcher_progress`
  - Streams `{ stage, progress, message }` updates dispatched back to Android's main looper for real-time stage feedback on `ProcessingScreen`.

## 3. Local Storage Isolation & Crash Recovery

All files reside inside app-private documents storage (`<appDocs>/mazphere_data/`):

```
mazphere_data/
├── sessions/
│   └── sess_<YYYYMMDD_HHmmss>_<uuid>/
│       ├── session.json              # Atomic-write manifest (status, mode, frames)
│       └── raw/                      # Immutable original captured photographs (NEVER overwritten)
│           └── frame_001_equator_<uuid>.jpg
├── panoramas/
│   └── pano_<YYYYMMDD_HHmmss>_<uuid>/
│       ├── metadata.json             # Dimensions, engine, validation, diagnostics
│       ├── mazphere_eq_<id>.jpg      # Strict 2:1 equirectangular output
│       └── mazphere_crop_<id>.jpg    # Optional tight-cropped preview for partial coverage
└── temp_processing/
    └── job_<id>/                     # Ephemeral scratch workspace; purged after job or recovery
```

**Crash Recovery Protocol:**
1. Before invoking the stitcher, `StitchingCoordinator` atomically marks `session.status = processing`.
2. On startup (`HomeController.loadDashboard(runRecovery: true)`), `LocalStorageService.recoverInterruptedSessions()` transitions any session left in `processing` to `interrupted`, purges orphaned `temp_processing/` directories, and preserves every raw photograph in `sessions/<id>/raw/`.
3. The Home Screen surfaces recoverable sessions so users can restitch without recapturing.

## 4. iOS Extensibility Plan

- `ios/Runner/Info.plist` already declares `NSCameraUsageDescription` and `NSMotionUsageDescription`.
- `PanoramaStitchingEngine` isolates platform execution: adding an iOS OpenCV/Metal implementation (`IosOpenCvStitchingEngine`) requires only implementing the same `com.mazphere.app/stitcher` MethodChannel contract in Swift without modifying Dart UI, capture, validation, or storage modules.
- Until native iOS OpenCV is wired, `StitchingCoordinator` automatically falls back to `DartSphericalStitchingEngine`.
