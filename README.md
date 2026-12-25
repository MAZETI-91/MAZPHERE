# MAZPHERE — Milestone 1: Foundation & 360° Camera Development

MAZPHERE is a modular Flutter mobile application targeting 360° Photo Sphere photography, interactive spherical viewing, and future AI creative editing.

**Milestone 1 Scope:** Photography foundation exclusively — camera access, guided multi-angle capture, OpenCV spherical panorama stitching, validated 2:1 equirectangular export, and local file management. AI features, cloud APIs, authentication, and online sync are intentionally excluded from this milestone.

## Architecture Overview

```
lib/
├── main.dart                         # Thin application entry point
├── app.dart                          # Material 3 root widget (Midnight Navy + Electric Cyan)
├── core/                             # Constants, theme, typed failures, domain models, math & validation utils, DI
├── features/
│   ├── camera/                       # Camera permissions, Flutter CameraX gateway, standalone Camera Screen
│   ├── panorama_capture/             # Gyro/accel orientation fusion, multi-row spherical capture plans, HUD Capture Screen
│   ├── panorama_processing/          # Android OpenCV MethodChannel bridge, pure-Dart spherical engine, EquirectangularValidator, Processing Screen
│   └── gallery/                      # Isolated local storage, crash recovery, Home Screen, Panorama Result Screen
└── shared/                           # Reusable status badges, telemetry tiles, error states, brand mark

android/app/src/main/kotlin/com/mazphere/mazphere/
├── MainActivity.kt                   # MethodChannel & EventChannel registration (background coroutines)
└── stitching/
    ├── OpenCvPanoramaStitcher.kt     # 9-stage OpenCV 4.12.0 spherical stitching engine
    ├── SphericalMath.kt              # Pure-Kotlin SO(3) rotation decomposition, focal search, loop closure, coverage math
    └── ImageIoHelper.kt              # EXIF orientation normalization & safe resizing (originals untouched)
```

## Key Technical Documentation

- [Architecture Specification](docs/ARCHITECTURE.md)
- [Guided Capture Methodology & Smartphone Limitations](docs/CAPTURE_METHODOLOGY.md)
- [OpenCV Stitching Baseline Evaluation & Equirectangular Validation](docs/STITCHING_AND_EQUIRECTANGULAR.md)

## Build & Test Commands

```powershell
# Static analysis
flutter analyze

# Automated Dart/Flutter unit, storage, stitching, equirectangular, and widget tests
flutter test --reporter expanded

# Android Kotlin JVM unit tests (SphericalMath SO(3) solver & coverage math)
cd android
.\gradlew.bat testDebugUnitTest

# Build Android debug APK (bundles libopencv_java4.so from org.opencv:opencv:4.12.0)
flutter build apk --debug
```

## Hardware Verification Note

Automated tests verify camera permission state transitions, guided capture planning, image validation, local storage isolation/recovery, synthetic 360° spherical stitching, partial/failure handling, 2:1 equirectangular validation, wraparound continuity, and UI rendering. Live physical camera preview and real-world handheld stitching require testing on a physical Android device with camera and IMU sensors.
