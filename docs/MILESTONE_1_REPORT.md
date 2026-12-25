# MAZPHERE — Milestone 1 Final Engineering Report

**Final Status:** **`PARTIALLY COMPLETED`** *(Software foundation, modular Flutter architecture, native Android OpenCV 4.12.0 spherical stitching engine, 2:1 equirectangular validator, UI screens, local storage, APK build, and 21 automated tests are complete and passing; physical Android device testing could not be performed because no Android hardware or emulator is attached in this environment.)*

---

## 1. Executive Summary

Milestone 1 establishes the complete photography foundation for **MAZPHERE** at `D:\Experiment Area\Project\MAZPHERE` without implementing out-of-scope AI, cloud, authentication, or subscription features.

Key verified outcomes:
- Initialized a clean modular Flutter application (`core/`, `features/camera/`, `features/panorama_capture/`, `features/panorama_processing/`, `features/gallery/`, `shared/`) with a minimal entry point (`lib/main.dart`) and Midnight Navy + Electric Cyan visual identity.
- Integrated official prebuilt **OpenCV 4.12.0** (`org.opencv:opencv:4.12.0`) into native Android Kotlin over a Flutter `MethodChannel` / `EventChannel`, bundling `libopencv_java4.so` across `arm64-v8a`, `armeabi-v7a`, and `x86_64`.
- Evaluated upstream OpenCV `Stitcher` (`cv::Stitcher`) and documented why official Android Maven AARs exclude Java `Stitcher` bindings and why a transparent 9-stage custom spherical pipeline (`AKAZE`/`ORB` → `BFMatcher` + Lowe's ratio → RANSAC homography → focal length optimization + `SO(3)` polar decomposition → spanning tree + iterative `SO(3)` Lie-algebra loop closure → exposure gain compensation + equirectangular `Imgproc.remap` + feather blending) is superior for honest partial/failure reporting and `2:1` spherical output.
- Implemented an algorithmically identical pure-Dart spherical engine (`DartSphericalStitchingEngine`) for cross-platform fallback and real-pixel automated validation, proving 12/12 frame 360° loop-closed stitching (`1.39 px` mean reprojection error, `256.05 px` focal length convergence vs `256.053 px` ground truth, `Δ=8.9 RGB` wraparound continuity).
- Verified `flutter analyze` (**0 issues**), **17/17 Flutter automated tests**, **4/4 Android Kotlin JVM unit tests**, and a clean Android debug APK build (`build\app\outputs\flutter-apk\app-debug.apk`).
- Real-device testing on physical Android hardware remains **unverified** (`adb devices -l` returned 0 devices and no Android emulator is installed).

---

## 2. Environment Information

| Component | Verified Value |
| :--- | :--- |
| **Operating System** | Windows 11 (26H2, Build 26300, x64) |
| **Workspace Target** | `D:\Experiment Area\Project\MAZPHERE` (verified empty prior to creation) |
| **Storage Free Space** | `D:\` 163.36 GB free / 300.13 GB; `C:\` 48.27 GB free / 174.59 GB |
| **Flutter SDK** | `3.35.7` (channel `stable`, revision `adc9010625`) at `D:\Experiment Area\sdks\flutter` |
| **Dart SDK** | `3.9.2` (windows_x64) |
| **Java / JDK** | OpenJDK Temurin `17.0.21.1` (`JAVA_HOME=D:\Experiment Area\sdks\Java\jdk-17`) |
| **Android SDK** | `D:\Experiment Area\sdks\Android\Sdk` (platforms `android-33..36`, build-tools `35.0.0` & `36.0.0`, NDK `27.0.12077973`, CMake `3.22.1`) |
| **Gradle / AGP / Kotlin** | Gradle `8.14`, Android Gradle Plugin `8.11.1`, Kotlin `2.2.20` |
| **Android Emulators** | None installed (`emulator/` and `system-images/` absent) |
| **Connected Devices** | None (`adb devices -l` returned empty list) |
| **Workstation Constraints** | `ANDROID_HOME` path contains spaces (`D:\Experiment Area\...`), warned by `flutter doctor` as breaking NDK C++ builds; Visual Studio C++ not installed. |

---

## 3. Implemented Architecture

- **Presentation Layer:** 5 focused screens (`HomeScreen`, `CameraScreen`, `PanoramaCaptureScreen`, `ProcessingScreen`, `PanoramaResultScreen`) driven by `ChangeNotifier` view models/controllers (`HomeController`, `CameraViewModel`, `GuidedCaptureController`, `ProcessingController`).
- **Domain Layer:** Strongly typed immutable models (`CaptureMode`, `CaptureTarget`, `CapturedFrame`, `CaptureSession`, `StitchingStatus`, `CoverageClassification`, `EquirectangularValidation`, `PanoramaMetadata`), typed failure hierarchy (`PermissionFailure`, `CameraFailure`, `StitchingFailure`, `StorageFailure`), abstract hardware/storage/stitcher gateways (`CameraPermissionGateway`, `CameraGateway`, `OrientationSensorGateway`, `StorageRepository`, `PanoramaStitchingEngine`), `GuidedCapturePlan`, and `EquirectangularValidator`.
- **Data & Native Layer:**
  - `FlutterCameraService` (wrapping `camera` / Android CameraX) & `PermissionService` (`permission_handler`).
  - `SensorsPlusOrientationService` (accelerometer gravity + gyroscope integration complementary filter).
  - `AndroidOpenCvStitchingEngine` (`MethodChannel("com.mazphere.app/stitcher")` + `EventChannel("com.mazphere.app/stitcher_progress")`) calling native Kotlin `OpenCvPanoramaStitcher` + `SphericalMath` + `ImageIoHelper` off-UI-thread via Kotlin coroutines.
  - `DartSphericalStitchingEngine` (pure-Dart mirror enabling cross-platform fallback & deterministic pixel testing).
  - `LocalStorageService` with atomic JSON manifests, isolated directories (`sessions/<id>/raw/`, `panoramas/<id>/`, `temp_processing/<job>/`), and startup crash recovery.
- **iOS Readiness:** `ios/Runner/Info.plist` includes `NSCameraUsageDescription` and `NSMotionUsageDescription`, and `PanoramaStitchingEngine` decouples native engines from Flutter UI/domain logic.

---

## 4. Project Directory Structure

```text
MAZPHERE/
├── README.md
├── pubspec.yaml
├── docs/
│   ├── ARCHITECTURE.md
│   ├── CAPTURE_METHODOLOGY.md
│   ├── STITCHING_AND_EQUIRECTANGULAR.md
│   └── MILESTONE_1_REPORT.md
├── lib/
│   ├── main.dart
│   ├── app.dart
│   ├── core/
│   │   ├── constants/app_constants.dart
│   │   ├── di/mazphere_dependencies.dart
│   │   ├── errors/app_failure.dart
│   │   ├── models/capture_models.dart
│   │   ├── models/panorama_models.dart
│   │   ├── theme/mazphere_theme.dart
│   │   └── utils/
│   │       ├── file_naming_utils.dart
│   │       ├── image_validation_utils.dart
│   │       └── orientation_math.dart
│   ├── features/
│   │   ├── camera/
│   │   │   ├── data/{camera_service.dart, permission_service.dart}
│   │   │   ├── domain/camera_repository.dart
│   │   │   └── presentation/{camera_screen.dart, camera_view_model.dart}
│   │   ├── panorama_capture/
│   │   │   ├── data/orientation_sensor_service.dart
│   │   │   ├── domain/guided_capture_plan.dart
│   │   │   └── presentation/{guided_capture_controller.dart, panorama_capture_screen.dart}
│   │   ├── panorama_processing/
│   │   │   ├── data/{android_opencv_stitching_engine.dart, dart_spherical_stitching_engine.dart, stitching_coordinator.dart}
│   │   │   ├── domain/{equirectangular_validator.dart, panorama_stitching_engine.dart, stitching_models.dart}
│   │   │   └── presentation/{processing_controller.dart, processing_screen.dart}
│   │   └── gallery/
│   │       ├── data/local_storage_service.dart
│   │       ├── domain/storage_repository.dart
│   │       └── presentation/{home_controller.dart, home_screen.dart, panorama_result_screen.dart}
│   └── shared/
│       └── widgets/mazphere_widgets.dart
├── android/
│   ├── settings.gradle.kts
│   ├── gradle/wrapper/gradle-wrapper.properties
│   └── app/
│       ├── build.gradle.kts
│       └── src/
│           ├── main/AndroidManifest.xml
│           ├── main/kotlin/com/mazphere/mazphere/
│           │   ├── MainActivity.kt
│           │   └── stitching/{ImageIoHelper.kt, OpenCvPanoramaStitcher.kt, SphericalMath.kt}
│           └── test/kotlin/com/mazphere/mazphere/stitching/SphericalMathTest.kt
├── ios/Runner/Info.plist
└── test/
    ├── camera_and_permissions_test.dart
    ├── guided_capture_test.dart
    ├── image_validation_and_storage_test.dart
    ├── stitching_and_equirectangular_test.dart
    └── widget_test.dart
```

---

## 5. Files Created and Modified

- **Dart Application Files (29):** `lib/main.dart`, `lib/app.dart`, 9 files in `lib/core/`, 5 files in `lib/features/camera/`, 4 files in `lib/features/panorama_capture/`, 8 files in `lib/features/panorama_processing/`, 5 files in `lib/features/gallery/`, 1 file in `lib/shared/` (35 Dart source files total including tests).
- **Android Native & Config Files (9):** `MainActivity.kt`, `OpenCvPanoramaStitcher.kt`, `SphericalMath.kt`, `ImageIoHelper.kt`, `SphericalMathTest.kt`, `android/app/build.gradle.kts`, `android/settings.gradle.kts`, `android/gradle/wrapper/gradle-wrapper.properties`, `android/app/src/main/AndroidManifest.xml`.
- **iOS & Project Config Files (2):** `pubspec.yaml`, `ios/Runner/Info.plist`.
- **Automated Tests (5):** `test/camera_and_permissions_test.dart`, `test/guided_capture_test.dart`, `test/image_validation_and_storage_test.dart`, `test/stitching_and_equirectangular_test.dart`, `test/widget_test.dart`.
- **Technical Documentation (5):** `README.md`, `docs/ARCHITECTURE.md`, `docs/CAPTURE_METHODOLOGY.md`, `docs/STITCHING_AND_EQUIRECTANGULAR.md`, `docs/MILESTONE_1_REPORT.md`.

---

## 6. Dependencies Installed

### Flutter / Dart (`pubspec.yaml`)
- `camera: ^0.11.1` (resolved `0.11.4` + `camera_android_camerax 0.6.30`) — camera preview & capture
- `permission_handler: ^11.4.0` (resolved `11.4.0`) — runtime permission & settings recovery
- `sensors_plus: ^6.1.1` (resolved `6.1.2`) — accelerometer & gyroscope streams for guided HUD
- `path_provider: ^2.1.5` (resolved `2.1.5`) — app-private storage roots
- `path: ^1.9.1` (resolved `1.9.1`) — path construction
- `image: ^4.3.0` (resolved `4.14.0`) — image validation, EXIF baking, pure-Dart fallback stitcher, equirectangular pixel validator
- `uuid: ^4.5.1` (resolved `4.7.0`) — collision-free unique filenames & IDs
- `intl: ^0.20.2` (resolved `0.20.3`) — timestamp formatting
- `cupertino_icons: ^1.0.8` (resolved `1.0.9`), dev `flutter_lints: ^5.0.0`

### Android Native (`android/app/build.gradle.kts`)
- `org.opencv:opencv:4.12.0` — official prebuilt OpenCV 4.12.0 Android AAR (`libopencv_java4.so` bundled for `arm64-v8a`, `armeabi-v7a`, `x86_64`)
- `androidx.exifinterface:exifinterface:1.4.0` — EXIF orientation normalization
- `org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0` — background coroutine execution
- `junit:junit:4.13.2` (testImplementation)

---

## 7. Camera Implementation Details

- **Permissions:** Explicit check/request workflow distinguishing `granted`, `denied`, `permanentlyDenied` (offers direct "Open System Settings" recovery), and `restricted`.
- **Camera Hardware Integration:** Uses Flutter `camera` backed by Android CameraX (`camera_android_camerax`). Disables flash to prevent luminance seams and locks AE/AF automatically after frame #1 (with manual unlock/lock toggle).
- **Standalone Camera Screen:** Live preview, single capture, captured frame filmstrip, per-frame delete & recapture, and direct handoff to stitching when `≥2` frames are captured.
- **Guided Panorama Capture Screen:**
  - Three explicit modes with honest coverage disclosure banners:
    - `Wide Arc (180°)` — 6 equator frames (30° step)
    - `360° Horizontal Ring` — 12 equator frames (30° step, ~44% overlap)
    - `Full 360° Multi-Row Sphere` — 26 frames (12 equator `0°`, 6 upper `+45°`, 6 staggered lower `-45°`, 1 zenith `+85°`, 1 nadir `-85°`)
  - Custom `CustomPainter` spherical reticle HUD with dynamic artificial horizon roll line, angular target offset vector, lock confirmation, optional 650 ms steady auto-capture, target selector, undo, and per-frame recapture.

---

## 8. Image Stitching Implementation Details

- **OpenCV `Stitcher` Baseline Evaluation:** Verified that `org.opencv:opencv:4.12.0` omits Java bindings for `cv::Stitcher` (`WRAP java` disabled upstream). Compiling C++ OpenCV locally was rejected due to `ANDROID_HOME` spaces breaking NDK tools and `cv::Stitcher`'s black-box failure behavior on handheld multi-row spheres.
- **Implemented 9-Stage Custom OpenCV Pipeline (`OpenCvPanoramaStitcher.kt` + `SphericalMath.kt`):**
  1. Read-only image load & EXIF orientation normalization (`ImageIoHelper.kt`), downscaling working copy to `≤1280px` long edge while preserving originals.
  2. Dimension & decode validation.
  3. OpenCV `AKAZE` feature detection (with `ORB` fallback on low-texture frames).
  4. `BFMatcher(NORM_HAMMING)` knnMatch + Lowe's ratio test (`0.75`).
  5. `Calib3d.findHomography(..., RANSAC, 4.0)` + conditioning checks + 48-step focal-length optimization + `SO(3)` polar decomposition + largest connected component + Prim maximum-inlier spanning tree + 15-iteration `SO(3)` Lie-algebra loop-closure averaging.
  6. Equirectangular spherical projection (`θ ∈ [-π, π]`, `φ ∈ [-π/2, π/2]`) using OpenCV `Imgproc.remap` (`INTER_LINEAR`) with reused native/JVM buffers.
  7. Exposure gain compensation (clamped `[0.80, 1.25]`) + quadratic center-distance feather blending.
  8. Strict three-way outcome classification: `success`, `partial` (explicit `failedFrameIndices`), or `failed` (zero fake output).
  9. Export of `2:1` equirectangular JPEG (`Q=93`) + optional tight-cropped band preview when uncovered area exceeds 10%.

---

## 9. Equirectangular Output Validation

`EquirectangularValidator` inspects every written output directly on disk:
- Verifies file integrity, decode validity, and exact `2:1` aspect ratio (`|W/H - 2.0| ≤ 0.015`).
- Computes horizontal coverage (`0..360°`), vertical coverage (`0..180°`), and blank/missing area ratio (`0..1`).
- Verifies horizontal wraparound continuity by comparing pixel columns `x = 0` and `x = width - 1` across all covered seam rows (threshold `mean RGB delta ≤ 30.0`).
- **Honest Complete-Sphere Rule:** `isCompleteSphere = true` ONLY if `2:1` ratio passes AND `captureMode.supportsFullSphereCoverage` AND horizontal `≥350°` AND vertical `≥165°` AND blank area `≤5%` AND wraparound continuity passes.

**Verified End-to-End Synthetic 360° Ring Telemetry (`1024×512`):**
- Frames aligned: **12 / 12**, verified edges: **12**, loop closure applied: **`true`**
- Focal length estimated: **`256.05 px`** (ground truth: `256.053 px`)
- Mean reprojection error: **`1.39 px`**
- Aspect ratio: **`2.00:1`** (`1024 × 512`), horizontal span: **`360.0°`**, vertical span: **`50.6°`**, blank polar area: **`72.6%`**
- Wraparound seam continuity: **PASSED** (`mean RGB edge delta = 8.86`)
- Classification: **`horizontal360Only`** (`isCompleteSphere = false` — honestly discloses uncovered zenith/nadir caps)

---

## 10. Test Results

| Suite | Command | Result | Scope Verified |
| :--- | :--- | :--- | :--- |
| **Static Analysis** | `flutter analyze` | **PASS (0 issues)** | All Dart code in `lib/` and `test/`. |
| **Flutter Automated Suite** | `flutter test --reporter expanded` | **PASS (17/17)** | Camera init & errors (3), guided capture plans & wraparound alignment (3), image validation & storage/crash recovery (4), end-to-end 360° stitching / partial / failure / equirectangular validation (4), UI widgets & responsive layout (3). |
| **Android Kotlin JVM Suite** | `.\gradlew.bat :app:testDebugUnitTest --offline` | **PASS (4/4)** | `SphericalMathTest`: `SO(3)` polar projection, Rodrigues `log`/`exp` inverse identity, 12-frame 360° global rotation + loop closure solver, coverage mask analysis. |
| **Android Debug APK Build** | `flutter build apk --debug` | **PASS** | `build\app\outputs\flutter-apk\app-debug.apk` built cleanly; verified `libopencv_java4.so` bundled for `arm64-v8a` (22.38 MB), `armeabi-v7a` (14.90 MB), `x86_64` (53.24 MB). |
| **Real-Device Android Testing** | `adb devices -l` | **NOT RUN (UNAVAILABLE)** | 0 physical Android devices attached; no Android emulator installed. Live camera preview, real IMU feel, and on-device `libopencv_java4.so` JNI runtime remain unverified. |

---

## 11. Screenshots / Visual Proof of Functionality

- **Real-Device Camera/UI Screenshots:** Not captured (no Android device or emulator available).
- **Verified Algorithmic Pipeline Outputs (Synthetic 12-Frame 360° Ring):** Generated directly by `StitchingCoordinator` + `DartSphericalStitchingEngine` + `EquirectangularValidator`:
  - `mazphere_synthetic_360_equirectangular.jpg` (`1024×512`, 2:1 equirectangular canvas showing seamless 360° horizon stitching + honestly preserved blank polar caps)
  - `mazphere_synthetic_360_cropped.jpg` (tight-cropped stitched 360° horizon band)

---

## 12. Known Limitations

1. **Unverified Real-Device Execution:** CameraX preview, Android runtime permission dialogs, live gyroscope/accelerometer responsiveness, and Android ARM `libopencv_java4.so` runtime stitching have not yet been executed on a physical smartphone.
2. **Debug APK Size (237 MB universal):** Bundling OpenCV for 3 ABIs (`arm64-v8a`, `armeabi-v7a`, `x86_64`) inflates the universal debug APK; production builds should use `--split-per-abi` or Android App Bundles (`.aab`).
3. **Single-Scale Feather Blending & Parallax:** Handheld parallax on close objects (<2 m) can still cause soft ghosting without graph-cut seam finding and multi-band Laplacian pyramid blending.
4. **Featureless Zenith/Nadir Caps:** Textureless sky or plain ceilings can cause zenith/nadir frames to remain unmatched until IMU-constrained joint bundle adjustment is added.
5. **Flat 2D Preview Only:** `PanoramaResultScreen` uses `InteractiveViewer` (pan/zoom flat projection); an interactive 3D spherical 360° viewer belongs to Milestone 2.

---

## 13. Remaining Tasks (To Reach Full Milestone 1 Sign-Off)

1. Connect a physical Android device (USB debugging enabled) and install `build\app\outputs\flutter-apk\app-debug.apk`.
2. Verify live camera preview, permission grant/denial dialogs, guided HUD sensor responsiveness, and capture of real-world 180° arc, 360° horizontal ring, and 26-frame multi-row sequences.
3. Verify on-device `OpenCvPanoramaStitcher` JNI execution (`android_opencv_4.12_spherical_v1`), runtime memory/latency, and inspect real-world stitched equirectangular outputs.
4. Capture real-device screenshots/recordings and append real-device test evidence to this report.

---

## 14. Recommendations for Milestone 2 (Pending Supervisor Approval)

1. **Interactive 360° Spherical Viewer:** Implement hardware-accelerated equirectangular sphere rendering (touch drag + gyroscope look-around) to inspect panoramas immersively.
2. **Upgraded Stitching Quality:** Add multi-band Laplacian pyramid blending, graph-cut optimal seam finding, Camera2 intrinsic focal length readout (`LENS_INFO_AVAILABLE_FOCAL_LENGTHS`), and Levenberg-Marquardt spherical bundle adjustment with IMU gravity priors.
3. **APK Optimization:** Enable ABI splits (`arm64-v8a` focus) and R8 shrinking for release builds.
4. **iOS Native Parity:** Implement `IosOpenCvStitchingEngine` behind the existing `com.mazphere.app/stitcher` channel.
5. **AI Studio Preparation:** Only after real-device Milestone 1 sign-off and Milestone 2 viewer stability, introduce clean repository boundaries for future AI editing pipelines.

---

### Milestone 1 Acceptance Criteria Checklist

- [x] Flutter application builds successfully.
- [x] Camera permissions work *(implemented & unit-tested; on-device dialog pending physical device)*.
- [ ] Camera preview works on a real device *(unverified — no physical device attached)*.
- [x] Multiple photographs can be captured *(implemented & unit-tested; physical hardware pending)*.
- [x] Guided capture workflow works *(implemented & unit-tested; physical IMU feel pending)*.
- [x] Image stitching pipeline works *(Android OpenCV compiled + Kotlin math tested + Dart mirror verified end-to-end)*.
- [x] Panorama output can be generated.
- [x] Equirectangular output is validated.
- [x] Generated images can be saved locally.
- [x] Original images remain intact.
- [x] Errors are handled properly.
- [x] Automated tests pass *(17/17 Flutter + 4/4 Kotlin JVM; 0 analyze issues)*.
- [ ] Real-device testing results are documented *(pending physical Android device)*.
- [x] Technical documentation is complete.

**Final Status:** **`PARTIALLY COMPLETED`**
