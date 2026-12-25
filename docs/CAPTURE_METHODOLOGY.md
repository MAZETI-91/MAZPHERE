# Guided Capture Methodology & Smartphone Limitations

## 1. Capture Modes & Honest Coverage Claims

MAZPHERE Milestone 1 implements three explicit capture plans in `GuidedCapturePlan`. Coverage claims are strictly tied to actual spherical sampling geometry:

| Capture Mode | Targets | Elevation Rows | Nominal Horizontal Overlap (54° HFOV) | Claims Complete 360° Sphere? |
| :--- | :---: | :--- | :---: | :---: |
| **Wide Arc (`wide_arc_180`)** | 6 | Equator `0°` (`0°..150°`, 30° step) | ~44% | **No** (partial horizontal arc) |
| **360° Horizontal Ring (`horizontal_ring_360`)** | 12 | Equator `0°` (`0°..330°`, 30° step) | ~44% | **No** (horizon band only; sky & ground caps blank) |
| **Full 360° Multi-Row Sphere (`multi_row_sphere`)** | 26 | Equator `0°` (12 × 30°), Upper `+45°` (6 × 60°), Lower `-45°` (6 × 60°, staggered +30°), Zenith `+85°` (1), Nadir `-85°` (1) | ~44% horiz / ~34% vert | **Only if** post-stitch validation verifies ≥350°×165°, ≤5% blank area, and wraparound continuity |

### Overlap Rationale
Feature-based RANSAC alignment requires reliable overlapping visual texture between adjacent frames. Assuming a typical smartphone primary lens (~54° horizontal × ~68° vertical FOV in portrait orientation):
- A 30° equatorial step yields `1 - 30/54 ≈ 44.4%` horizontal overlap, leaving generous margin even with handheld orientation jitter (±8°).
- At `±45°` elevation, the circle of latitude shrinks by `cos(45°) ≈ 0.707`, so 6 targets spaced 60° in yaw correspond to `60° × 0.707 = 42.4°` great-circle separation, maintaining overlap while keeping total capture count practical (26 shots).
- Lower-ring targets are staggered by `+30°` (`30°, 90°, ...`) relative to the upper ring so vertical seams do not stack along identical meridians.

## 2. Orientation Sensor Fusion

`SensorsPlusOrientationService` fuses:
- **Accelerometer gravity vector** (low-pass filtered, α = 0.22) for drift-free **pitch** (`-90°..+90°`) and **roll** (`-180°..+180°`).
- **Gyroscope angular rate integration** projected onto world gravity axis for responsive relative **yaw** (`0°..360°`), anchored at `0°` when capture begins (`recenterYaw()`).

Avoiding absolute magnetometer heading as the primary yaw source prevents severe indoor magnetic distortion near steel beams, desks, and electronics. Alignment error is computed via **great-circle spherical angular distance** (`OrientationMath.sphericalAngularDistanceDeg`) rather than naive Euclidean `(Δyaw, Δpitch)`, remaining mathematically stable near the zenith and nadir poles.

## 3. Documented Limitations of Smartphone-Based 360° Capture

1. **Nodal Point / Parallax Error:** Handheld rotation naturally pivots around the photographer's torso/wrist rather than the camera lens entrance pupil (no-parallax point). Nearby objects (< 2 m) shift relative to distant backgrounds across frames, producing ghosting or failed RANSAC edges in tight indoor rooms.
2. **Gyroscope Yaw Drift:** Uncalibrated MEMS gyroscopes accumulate ~0.5°–2°/min drift over long 26-frame captures. Guided HUD targets help frame spacing, while final alignment relies on visual feature matching + SO(3) loop-closure relaxation rather than trusting raw IMU angles blindly.
3. **Auto-Exposure (AE) and Auto-White-Balance (AWB) Drift:** Pointing from bright windows/sky to shaded interiors causes visible brightness jumps. MAZPHERE automatically locks AE/AF after frame #1 (with manual toggle) and applies per-frame luminance gain compensation during blending, though some Android Camera2 HALs ignore exposure lock.
4. **Textureless Zenith & Nadir Regions:** Blue skies, plain white ceilings, and uniform asphalt floors contain very few corner features (`AKAZE`/`ORB`), making zenith and nadir caps prone to partial stitching (unmatched cap frames) unless paired with strong IMU pose priors in a constrained bundle adjuster (planned for Milestone 2).
5. **Photographer & Tripod Nadir Occlusion:** Capturing the `-85°` nadir shot handheld inevitably includes the user's shoes/feet or requires stepping aside, introducing severe parallax at the nadir pole.
6. **Rolling Shutter & Motion Blur:** CMOS rolling shutter during continuous panning skews vertical lines; users must pause briefly at each target lock (the optional auto-capture mode enforces a 650 ms steady dwell before triggering).
