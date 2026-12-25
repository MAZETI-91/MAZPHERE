import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

import '../../../core/models/capture_models.dart';

/// Downscaled in-memory representation of a captured frame for fast spherical
/// preview compositing and instant Undo/Retake reconstruction.
class _CachedPreviewPatch {
  const _CachedPreviewPatch({
    required this.frameId,
    required this.width,
    required this.height,
    required this.rgbBytes,
    required this.yawDeg,
    required this.pitchDeg,
    required this.rollDeg,
    required this.horizontalFovDeg,
  });

  final String frameId;
  final int width;
  final int height;
  final Uint8List rgbBytes;
  final double yawDeg;
  final double pitchDeg;
  final double rollDeg;
  final double horizontalFovDeg;
}

/// Output snapshot produced by [ProgressiveSphereRenderer] after projecting
/// captured frames onto the dark 2:1 equirectangular preview canvas.
class ProgressiveSphereSnapshot {
  const ProgressiveSphereSnapshot({
    required this.width,
    required this.height,
    required this.rgbaBytes,
    required this.coveredPixelCount,
    required this.lastRenderDurationMs,
    required this.frameCount,
    this.uiImage,
  });

  final int width;
  final int height;
  final Uint8List rgbaBytes;
  final int coveredPixelCount;
  final int lastRenderDurationMs;
  final int frameCount;
  final ui.Image? uiImage;

  double get coverageRatio =>
      (width * height) == 0 ? 0.0 : (coveredPixelCount / (width * height)).clamp(0.0, 1.0);

  bool get isCompletelyDark => coveredPixelCount == 0;
}

/// Lightweight off-UI-thread progressive spherical equirectangular preview renderer.
///
/// Architecture:
/// - Starts as a completely dark 2:1 equirectangular buffer (`512×256` RGBA).
/// - Projects each newly captured frame onto its approximate spherical coordinates
///   `(yawDeg, pitchDeg, rollDeg, horizontalFovDeg)` using 3D camera ray inverse mapping
///   and quadratic edge feathering inside a background isolate (`Isolate.run`), keeping
///   the Flutter UI thread completely responsive.
/// - Uncaptured spherical regions remain dark (`#050811`).
/// - Caches small downscaled RGB patches (~55 KB each) so Undo and Retake cleanly
///   re-render the sphere without the removed frame in ~15 ms.
///
/// NOTE: This live preview is an orientation-based approximation, NOT the final
/// feature-stitched and validated equirectangular panorama.
class ProgressiveSphereRenderer {
  ProgressiveSphereRenderer({
    this.canvasWidth = 512,
    this.canvasHeight = 256,
    this.maxPatchLongEdge = 160,
  });

  final int canvasWidth;
  final int canvasHeight;
  final int maxPatchLongEdge;

  final List<_CachedPreviewPatch> _patches = [];
  ProgressiveSphereSnapshot? _latestSnapshot;

  // Background near-black Midnight Navy RGBA for uncaptured regions.
  static const int _darkR = 5;
  static const int _darkG = 8;
  static const int _darkB = 17;

  ProgressiveSphereSnapshot get snapshot =>
      _latestSnapshot ?? _createEmptySnapshot();

  int get patchCount => _patches.length;

  /// Creates an initial completely dark equirectangular buffer (0 captured pixels).
  ProgressiveSphereSnapshot _createEmptySnapshot() {
    final rgba = _allocateDarkRgba(canvasWidth, canvasHeight);
    return ProgressiveSphereSnapshot(
      width: canvasWidth,
      height: canvasHeight,
      rgbaBytes: rgba,
      coveredPixelCount: 0,
      lastRenderDurationMs: 0,
      frameCount: 0,
    );
  }

  /// Decodes and downscales [frame] off-UI-thread, caches it, and projects all
  /// captured regions onto the dark spherical equirectangular preview buffer.
  Future<ProgressiveSphereSnapshot> addFrame(
    CapturedFrame frame, {
    bool decodeToUiImage = true,
  }) async {
    final sw = Stopwatch()..start();
    final patch = await Isolate.run(
      () => _loadAndDownscalePatch(
        filePath: frame.filePath,
        frameId: frame.id,
        yawDeg: frame.yawDeg,
        pitchDeg: frame.pitchDeg,
        rollDeg: frame.rollDeg,
        horizontalFovDeg: frame.horizontalFovDeg,
        maxLongEdge: maxPatchLongEdge,
      ),
    );
    if (patch != null) {
      _patches.removeWhere((p) => p.frameId == frame.id);
      _patches.add(patch);
    }
    return _compositeAll(sw, decodeToUiImage: decodeToUiImage);
  }

  /// Removes [frameId] (for Undo or Retake) and re-renders the dark spherical buffer
  /// so the removed region returns cleanly to dark.
  Future<ProgressiveSphereSnapshot> removeFrame(
    String frameId, {
    bool decodeToUiImage = true,
  }) async {
    final sw = Stopwatch()..start();
    _patches.removeWhere((p) => p.frameId == frameId);
    return _compositeAll(sw, decodeToUiImage: decodeToUiImage);
  }

  /// Resets the preview canvas back to completely dark.
  Future<ProgressiveSphereSnapshot> clear({bool decodeToUiImage = true}) async {
    final sw = Stopwatch()..start();
    _patches.clear();
    return _compositeAll(sw, decodeToUiImage: decodeToUiImage);
  }

  Future<ProgressiveSphereSnapshot> _compositeAll(
    Stopwatch sw, {
    required bool decodeToUiImage,
  }) async {
    final patchesCopy = List<_CachedPreviewPatch>.from(_patches);
    final w = canvasWidth;
    final h = canvasHeight;

    if (patchesCopy.isEmpty) {
      sw.stop();
      _latestSnapshot?.uiImage?.dispose();
      _latestSnapshot = ProgressiveSphereSnapshot(
        width: w,
        height: h,
        rgbaBytes: _allocateDarkRgba(w, h),
        coveredPixelCount: 0,
        lastRenderDurationMs: sw.elapsedMilliseconds,
        frameCount: 0,
        uiImage: null,
      );
      return _latestSnapshot!;
    }

    final result = await Isolate.run(
      () => _projectPatchesToEquirectangular(
        patches: patchesCopy,
        eqW: w,
        eqH: h,
      ),
    );

    ui.Image? gpuImage;
    if (decodeToUiImage) {
      gpuImage = await _decodeRgbaToUiImage(result.rgba, w, h);
    }
    sw.stop();

    _latestSnapshot?.uiImage?.dispose();
    _latestSnapshot = ProgressiveSphereSnapshot(
      width: w,
      height: h,
      rgbaBytes: result.rgba,
      coveredPixelCount: result.coveredPixels,
      lastRenderDurationMs: sw.elapsedMilliseconds,
      frameCount: patchesCopy.length,
      uiImage: gpuImage,
    );
    return _latestSnapshot!;
  }

  void dispose() {
    _latestSnapshot?.uiImage?.dispose();
    _latestSnapshot = null;
    _patches.clear();
  }

  static Uint8List _allocateDarkRgba(int w, int h) {
    final bytes = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      final o = i * 4;
      bytes[o] = _darkR;
      bytes[o + 1] = _darkG;
      bytes[o + 2] = _darkB;
      bytes[o + 3] = 255;
    }
    return bytes;
  }

  static Future<ui.Image> _decodeRgbaToUiImage(
    Uint8List rgba,
    int width,
    int height,
  ) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  /// Runs inside a background isolate: reads photo read-only, bakes EXIF, downscales.
  static _CachedPreviewPatch? _loadAndDownscalePatch({
    required String filePath,
    required String frameId,
    required double yawDeg,
    required double pitchDeg,
    required double rollDeg,
    required double horizontalFovDeg,
    required int maxLongEdge,
  }) {
    final file = File(filePath);
    if (!file.existsSync()) return null;
    final rawBytes = file.readAsBytesSync();
    final decoded = img.decodeImage(rawBytes);
    if (decoded == null) return null;
    final oriented = img.bakeOrientation(decoded);

    final longEdge = math.max(oriented.width, oriented.height);
    final scaled = longEdge > maxLongEdge
        ? img.copyResize(
            oriented,
            width: oriented.width >= oriented.height ? maxLongEdge : null,
            height: oriented.height > oriented.width ? maxLongEdge : null,
            interpolation: img.Interpolation.linear,
          )
        : oriented;

    final pw = scaled.width;
    final ph = scaled.height;
    final rgb = Uint8List(pw * ph * 3);
    var outIdx = 0;
    for (var y = 0; y < ph; y++) {
      for (var x = 0; x < pw; x++) {
        final px = scaled.getPixel(x, y);
        rgb[outIdx++] = px.r.toInt().clamp(0, 255);
        rgb[outIdx++] = px.g.toInt().clamp(0, 255);
        rgb[outIdx++] = px.b.toInt().clamp(0, 255);
      }
    }
    return _CachedPreviewPatch(
      frameId: frameId,
      width: pw,
      height: ph,
      rgbBytes: rgb,
      yawDeg: yawDeg,
      pitchDeg: pitchDeg,
      rollDeg: rollDeg,
      horizontalFovDeg: horizontalFovDeg,
    );
  }

  /// Runs inside a background isolate: projects all captured patches onto a dark
  /// `eqW × eqH` 2:1 equirectangular sphere using 3D rotation & bilinear sampling.
  static ({Uint8List rgba, int coveredPixels}) _projectPatchesToEquirectangular({
    required List<_CachedPreviewPatch> patches,
    required int eqW,
    required int eqH,
  }) {
    final pixelCount = eqW * eqH;
    final rgba = _allocateDarkRgba(eqW, eqH);
    if (patches.isEmpty) {
      return (rgba: rgba, coveredPixels: 0);
    }

    final accR = Float32List(pixelCount);
    final accG = Float32List(pixelCount);
    final accB = Float32List(pixelCount);
    final accW = Float32List(pixelCount);

    // Precompute equirectangular sphere rays:
    // u = eqW/2 => theta = 0° (session start ahead), u = 0 => -180°, u = eqW => +180°.
    // v = 0 => phi = -90° (zenith sky, -Y in camera coords), v = eqH => +90° (nadir ground, +Y).
    final cosTheta = Float64List(eqW);
    final sinTheta = Float64List(eqW);
    for (var x = 0; x < eqW; x++) {
      final theta = ((x + 0.5) / eqW) * (2.0 * math.pi) - math.pi;
      cosTheta[x] = math.cos(theta);
      sinTheta[x] = math.sin(theta);
    }
    final cosPhi = Float64List(eqH);
    final sinPhi = Float64List(eqH);
    for (var y = 0; y < eqH; y++) {
      final phi = ((y + 0.5) / eqH) * math.pi - (math.pi * 0.5);
      cosPhi[y] = math.cos(phi);
      sinPhi[y] = math.sin(phi);
    }

    for (final patch in patches) {
      final pw = patch.width;
      final ph = patch.height;
      final cx = pw * 0.5;
      final cy = ph * 0.5;
      final clampedFov = patch.horizontalFovDeg.clamp(30.0, 115.0);
      final f = (pw * 0.5) / math.tan((clampedFov * math.pi / 180.0) * 0.5);
      final invHalfW = 2.0 / pw;
      final invHalfH = 2.0 / ph;

      // World-to-camera rotation R = R_roll * R_pitch * R_yaw.
      final r = _buildWorldToCameraRotation(
        yawDeg: patch.yawDeg,
        pitchDeg: patch.pitchDeg,
        rollDeg: patch.rollDeg,
      );
      final m00 = r[0];
      final m01 = r[1];
      final m02 = r[2];
      final m10 = r[3];
      final m11 = r[4];
      final m12 = r[5];
      final m20 = r[6];
      final m21 = r[7];
      final m22 = r[8];
      final rgb = patch.rgbBytes;

      for (var y = 0; y < eqH; y++) {
        final cp = cosPhi[y];
        final sp = sinPhi[y];
        final rowOff = y * eqW;
        for (var x = 0; x < eqW; x++) {
          final dx = sinTheta[x] * cp;
          final dy = sp;
          final dz = cosTheta[x] * cp;

          final cz = m20 * dx + m21 * dy + m22 * dz;
          if (cz <= 0.12) continue;

          final cxRay = m00 * dx + m01 * dy + m02 * dz;
          final cyRay = m10 * dx + m11 * dy + m12 * dz;
          final u = f * (cxRay / cz) + cx;
          final v = f * (cyRay / cz) + cy;
          if (u < 0.5 || u >= pw - 1.5 || v < 0.5 || v >= ph - 1.5) continue;

          final x0 = u.floor();
          final y0 = v.floor();
          final fx = u - x0;
          final fy = v - y0;
          final i00 = (y0 * pw + x0) * 3;
          final i10 = i00 + 3;
          final i01 = i00 + pw * 3;
          final i11 = i01 + 3;

          final w00 = (1.0 - fx) * (1.0 - fy);
          final w10 = fx * (1.0 - fy);
          final w01 = (1.0 - fx) * fy;
          final w11 = fx * fy;

          final pr = rgb[i00] * w00 + rgb[i10] * w10 + rgb[i01] * w01 + rgb[i11] * w11;
          final pg = rgb[i00 + 1] * w00 + rgb[i10 + 1] * w10 + rgb[i01 + 1] * w01 + rgb[i11 + 1] * w11;
          final pb = rgb[i00 + 2] * w00 + rgb[i10 + 2] * w10 + rgb[i01 + 2] * w01 + rgb[i11 + 2] * w11;

          final wx = math.min(u, pw - 1.0 - u) * invHalfW;
          final wy = math.min(v, ph - 1.0 - v) * invHalfH;
          final edge = math.min(wx, wy).clamp(0.01, 1.0);
          final fw = edge * edge;

          final pIdx = rowOff + x;
          accR[pIdx] += pr * fw;
          accG[pIdx] += pg * fw;
          accB[pIdx] += pb * fw;
          accW[pIdx] += fw;
        }
      }
    }

    var covered = 0;
    for (var i = 0; i < pixelCount; i++) {
      final w = accW[i];
      if (w > 0.0) {
        covered++;
        final o = i * 4;
        rgba[o] = (accR[i] / w).round().clamp(0, 255);
        rgba[o + 1] = (accG[i] / w).round().clamp(0, 255);
        rgba[o + 2] = (accB[i] / w).round().clamp(0, 255);
        rgba[o + 3] = 255;
      }
    }
    return (rgba: rgba, coveredPixels: covered);
  }

  /// Builds 3×3 row-major world-to-camera rotation matching `SphericalMath`.
  static Float64List _buildWorldToCameraRotation({
    required double yawDeg,
    required double pitchDeg,
    required double rollDeg,
  }) {
    final yr = yawDeg * math.pi / 180.0;
    final pr = pitchDeg * math.pi / 180.0;
    final rr = rollDeg * math.pi / 180.0;

    final cy = math.cos(yr);
    final sy = math.sin(yr);
    final cp = math.cos(pr);
    final sp = math.sin(pr);
    final cr = math.cos(rr);
    final sr = math.sin(rr);

    // R_yaw (positive yaw = turn right):
    // [ cy, 0, -sy; 0, 1, 0; sy, 0, cy ]
    // R_pitch (positive pitch = tilt up):
    // [ 1, 0, 0; 0, cp, sp; 0, -sp, cp ]
    // R_py = R_pitch * R_yaw:
    final py00 = cy;
    final py01 = 0.0;
    final py02 = -sy;
    final py10 = sp * sy;
    final py11 = cp;
    final py12 = sp * cy;
    final py20 = cp * sy;
    final py21 = -sp;
    final py22 = cp * cy;

    // R_roll (around optical Z axis):
    // [ cr, sr, 0; -sr, cr, 0; 0, 0, 1 ]
    return Float64List.fromList([
      cr * py00 + sr * py10,
      cr * py01 + sr * py11,
      cr * py02 + sr * py12,
      -sr * py00 + cr * py10,
      -sr * py01 + cr * py11,
      -sr * py02 + cr * py12,
      py20,
      py21,
      py22,
    ]);
  }
}
