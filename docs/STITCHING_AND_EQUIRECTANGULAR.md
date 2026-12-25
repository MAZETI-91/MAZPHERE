# OpenCV Stitching Baseline Evaluation & Equirectangular Output Specification

## 1. Evaluation of OpenCV `Stitcher` as Initial Baseline

Milestone 1 Phase D requires evaluating OpenCV `Stitcher` (`cv::Stitcher`) as the initial baseline and honestly documenting limitations.

### Verified Technical Findings
1. **Official Android Maven AAR Excludes Java `Stitcher` Bindings:**
   Official OpenCV Android builds published to Maven Central (`org.opencv:opencv:4.12.0`, bundling `libopencv_java4.so`) omit `org.opencv.stitching.Stitcher` because OpenCV's upstream `modules/stitching/CMakeLists.txt` does not enable `WRAP java`. Calling `cv::Stitcher` on Android requires either compiling OpenCV C++ from source with custom JNI wrappers or using `opencv_dart` Native Assets CMake builds.
2. **Workstation NDK Path Constraint:**
   On this build workstation, `ANDROID_HOME` resides at `D:\Experiment Area\sdks\Android\Sdk` (contains a space), which `flutter doctor` explicitly warns breaks Android NDK/CMake builds; Visual Studio C++ is also not installed for host FFI testing. Using the official prebuilt `org.opencv:opencv:4.12.0` Maven AAR eliminates fragile NDK compilation while shipping full native C++ OpenCV performance (`AKAZE`, `ORB`, `BFMatcher`, `Calib3d.findHomography`, `Imgproc.remap`) across all Android ABIs.
3. **Algorithmic Limitations of Generic `cv::Stitcher` for Smartphone 360° Spheres:**
   Even when compiled from C++, `cv::Stitcher` in `PANORAMA` mode is a black box that:
   - Frequently returns generic `ERR_NEED_MORE_IMGS` or `ERR_HOMOGRAPHY_EST_FAIL` on multi-row handheld sequences without returning which subset of frames matched.
   - Cannot easily inject smartphone IMU pitch/roll priors or enforce an explicit `2:1` equirectangular canvas with documented blank polar regions when zenith/nadir frames lack texture.
   - Tends to crop aggressively to the inscribed rectangle, discarding wide coverage or breaking the `2:1` equirectangular aspect ratio needed by 360° viewers.

### Architectural Decision
MAZPHERE adopts a **custom 9-stage OpenCV 4.12.0 spherical stitching pipeline** in native Android Kotlin (`OpenCvPanoramaStitcher.kt` + `SphericalMath.kt`), paired with an algorithmically identical pure-Dart mirror (`DartSphericalStitchingEngine`) for cross-platform fallback and end-to-end automated pixel tests.

## 2. Implemented 9-Stage Stitching Pipeline

1. **Image Loading & EXIF Orientation Normalization (`ImageIoHelper`):** Decodes source images read-only, applies EXIF rotation/flip tags, and safely downscales working copies to `≤1280px` long edge to prevent Android OOM while keeping original files untouched.
2. **Image Validation:** Rejects missing, 0-byte, corrupt-header, undecodable, or undersized (`<128×128`) images with explicit per-frame error diagnostics.
3. **Feature Detection:** OpenCV `AKAZE` (scale/rotation invariant binary descriptors) with automatic `ORB (1800 keypoints)` fallback on low-contrast frames (`<80` AKAZE keypoints).
4. **Feature Matching:** Pairwise `BFMatcher(NORM_HAMMING).knnMatch(k=2)` filtered by **Lowe's ratio test (0.75)**, requiring `≥12` surviving matches.
5. **Alignment & 3D Spherical Solving (`SphericalMath.solveGlobalRotations`):**
   - Pairwise `Calib3d.findHomography(..., RANSAC, 4.0)` with strict inlier count/ratio thresholds and projective well-conditioning checks (determinant + positive corner projective depth).
   - 1D focal-length search around lens FOV prior minimizing symmetric rotational reprojection error of `K * R * K⁻¹`.
   - Polar decomposition + Gram-Schmidt projection onto exact `SO(3)` (`RᵀR = I`, `det(R) = +1`).
   - Largest connected component + Prim maximum-inlier spanning tree propagation (`R_j = R_{i→j} * R_i`).
   - **Iterative `SO(3)` Lie-Algebra Rotation Averaging** (15 iterations of Rodrigues `log`/`exp` relaxation) whenever cycle / 360° loop-closure edges exist, distributing cumulative yaw drift evenly around the ring.
6. **Spherical Equirectangular Warping:** Projects aligned frames directly onto a strict `2:1` equirectangular grid (`θ ∈ [-π, π]`, `φ ∈ [-π/2, π/2]`) using OpenCV `Imgproc.remap` (`INTER_LINEAR`) with reused native/JVM buffers.
7. **Exposure Gain Compensation & Feather Blending:** Normalizes per-frame luminance gain (clamped to `[0.80, 1.25]`) and blends overlapping pixels with smooth quadratic center-distance feather weights to suppress hard seam lines.
8. **Honest Three-Way Classification:**
   - `success`: All source frames loaded and aligned into a single consistent spherical graph (and for `multiRowSphere`, full-sphere validation passes).
   - `partial`: At least 2 frames aligned cleanly, while one or more frames failed loading/matching (explicitly reporting `failedFrameIndices`) or spherical coverage is incomplete.
   - `failed`: Fewer than 2 frames aligned or degenerate alignment. **No misleading output image is generated.**
9. **Export & Independent Validation:** Writes the `2:1` equirectangular JPEG (`Q=93`) plus an optional tight-cropped preview when blank area exceeds `10%`, then executes `EquirectangularValidator` directly on the written file.

## 3. Equirectangular Output Validation Rules

`EquirectangularValidator` enforces strict honesty (Phase E):
- **File Integrity & Decoding:** Confirms output file exists, is non-empty, and decodes cleanly.
- **2:1 Aspect Ratio:** Requires `|width / height - 2.0| ≤ 0.015`.
- **Angular Coverage & Blank Area:** Measures `horizontalCoverageDeg` (`0..360°`), `verticalCoverageDeg` (`0..180°`), and `missingAreaRatio` (`0..1`), explicitly logging uncovered zenith/nadir polar caps or missing yaw sectors.
- **Horizontal Wraparound Continuity:** Compares leftmost column `x = 0` against rightmost column `x = width - 1` across all rows where both sides carry stitched pixels. Requires at least 10% of rows covered at the seam (`wraparoundChecked = true`) and mean RGB absolute difference `≤ 30.0` (`wraparoundContinuityPassed = true`).
- **Complete Sphere Criterion (`isCompleteSphere`):** Returns `true` **ONLY** when ALL of the following hold simultaneously:
  1. `matchesTwoToOneRatio == true`
  2. `captureMode.supportsFullSphereCoverage == true` (`multiRowSphere`)
  3. `horizontalCoverageDeg >= 350.0°`
  4. `verticalCoverageDeg >= 165.0°`
  5. `missingAreaRatio <= 0.05` (≤ 5% blank)
  6. `wraparoundContinuityPassed == true`

A `2:1` image produced from a horizontal ring is always honestly classified as **`360° Horizontal Band (Partial Sphere)`**, never as a complete sphere.

## 4. What Remains for True Full-Sphere Quality in Milestone 2

To elevate handheld multi-row captures from Milestone 1's spherical foundation to studio-grade full 360°×180° spheres:
1. **Joint Spherical Bundle Adjustment (Levenberg-Marquardt)** optimizing per-frame rotations, focal length, and radial lens distortion (`k1, k2`) jointly with IMU gravity constraints (stabilizing featureless sky/ceiling caps).
2. **Graph-Cut Seam Finding + Multi-Band Laplacian Pyramid Blending** (replacing single-scale feathering) to eliminate ghosting from handheld parallax and preserve crisp high-frequency texture across seams.
3. **Interactive OpenGL / WebGL Spherical 360° Viewer** (equirectangular-to-rectilinear projection with touch drag + gyroscope look-around) in addition to the flat equirectangular inspector.
4. **Optional Real-Device Calibration Profile** reading Android `CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS` & `SENSOR_INFO_PHYSICAL_SIZE` directly via Camera2/CameraX for exact focal-length initialization.
