import 'capture_profile.dart';

/// Capture modes supported in MAZPHERE.
///
/// Only [multiRowSphere] targets full 360° × 180° spherical coverage.
/// Single-row modes explicitly declare partial vertical coverage so the UI
/// and output metadata never misrepresent a horizontal panorama as a full sphere.
enum CaptureMode {
  wideArc180(
    id: 'wide_arc_180',
    label: 'Wide Arc (180°)',
    shortLabel: '180° Arc',
    description:
        'Single horizontal sweep across 180°. Target count adapts dynamically to the selected environment profile and camera FOV.',
    supportsFullSphereCoverage: false,
    expectedHorizontalCoverageDeg: 180.0,
    expectedVerticalCoverageDeg: 68.0,
  ),
  horizontalRing360(
    id: 'horizontal_ring_360',
    label: '360° Horizontal Ring',
    shortLabel: '360° Ring',
    description:
        'Full 360° equator sweep with profile-adaptive spacing (N = ceil(360 / step)). Covers horizon wraparound only; sky/ground caps remain uncovered.',
    supportsFullSphereCoverage: false,
    expectedHorizontalCoverageDeg: 360.0,
    expectedVerticalCoverageDeg: 68.0,
  ),
  multiRowSphere(
    id: 'multi_row_sphere',
    label: 'Full 360° Multi-Row Sphere',
    shortLabel: 'Full Sphere',
    description:
        'Profile-configurable multi-row spherical plan (equator, upper, lower, zenith, nadir). Targets full 2:1 equirectangular coverage.',
    supportsFullSphereCoverage: true,
    expectedHorizontalCoverageDeg: 360.0,
    expectedVerticalCoverageDeg: 180.0,
  );

  const CaptureMode({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.description,
    required this.supportsFullSphereCoverage,
    required this.expectedHorizontalCoverageDeg,
    required this.expectedVerticalCoverageDeg,
  });

  final String id;
  final String label;
  final String shortLabel;
  final String description;
  final bool supportsFullSphereCoverage;
  final double expectedHorizontalCoverageDeg;
  final double expectedVerticalCoverageDeg;

  static CaptureMode fromId(String id) {
    return CaptureMode.values.firstWhere(
      (m) => m.id == id,
      orElse: () => CaptureMode.horizontalRing360,
    );
  }
}

enum CaptureRow {
  equator('equator', 'Horizon (0°)'),
  upper('upper', 'Upper Row'),
  lower('lower', 'Lower Row'),
  zenith('zenith', 'Zenith (+85°)'),
  nadir('nadir', 'Nadir (-85°)');

  const CaptureRow(this.id, this.label);

  final String id;
  final String label;

  static CaptureRow fromId(String id) {
    return CaptureRow.values.firstWhere(
      (r) => r.id == id,
      orElse: () => CaptureRow.equator,
    );
  }
}

/// A single spherical guidance target the user aligns with during capture.
class CaptureTarget {
  const CaptureTarget({
    required this.id,
    required this.index,
    required this.row,
    required this.targetYawDeg,
    required this.targetPitchDeg,
    this.toleranceDeg = 9.0,
  });

  final String id;
  final int index;
  final CaptureRow row;
  final double targetYawDeg;
  final double targetPitchDeg;
  final double toleranceDeg;

  Map<String, dynamic> toJson() => {
        'id': id,
        'index': index,
        'row': row.id,
        'targetYawDeg': targetYawDeg,
        'targetPitchDeg': targetPitchDeg,
        'toleranceDeg': toleranceDeg,
      };

  factory CaptureTarget.fromJson(Map<String, dynamic> json) => CaptureTarget(
        id: json['id'] as String,
        index: json['index'] as int,
        row: CaptureRow.fromId(json['row'] as String? ?? 'equator'),
        targetYawDeg: (json['targetYawDeg'] as num).toDouble(),
        targetPitchDeg: (json['targetPitchDeg'] as num).toDouble(),
        toleranceDeg: (json['toleranceDeg'] as num?)?.toDouble() ?? 9.0,
      );
}

/// Metadata for an immutable raw photograph captured during a session.
/// Preserves Milestone 1 JSON keys while adding Milestone 1.1 orientation,
/// FOV provenance, exposure telemetry, and stability diagnostics.
class CapturedFrame {
  const CapturedFrame({
    required this.id,
    required this.sequenceIndex,
    required this.filePath,
    required this.capturedAt,
    required this.yawDeg,
    required this.pitchDeg,
    required this.rollDeg,
    required this.width,
    required this.height,
    required this.fileSizeBytes,
    this.targetId,
    this.row = CaptureRow.equator,
    this.horizontalFovDeg = 54.0,
    this.verticalFovDeg = 68.0,
    this.cameraOrientation = 'portrait',
    this.fovSource = 'documented_fallback_54x68',
    this.exposureLocked = false,
    this.meanLuminance,
    this.exposureInfo = const <String, dynamic>{},
    this.angularVelocityDegPerSec = 0.0,
  });

  final String id;
  final int sequenceIndex;
  final String filePath;
  final DateTime capturedAt;
  final double yawDeg;
  final double pitchDeg;
  final double rollDeg;
  final int width;
  final int height;
  final int fileSizeBytes;
  final String? targetId;
  final CaptureRow row;
  final double horizontalFovDeg;
  final double verticalFovDeg;
  final String cameraOrientation;
  final String fovSource;
  final bool exposureLocked;
  final double? meanLuminance;
  final Map<String, dynamic> exposureInfo;
  final double angularVelocityDegPerSec;

  Map<String, dynamic> toJson() => {
        'id': id,
        'sequenceIndex': sequenceIndex,
        'filePath': filePath,
        'capturedAt': capturedAt.toUtc().toIso8601String(),
        'yawDeg': yawDeg,
        'pitchDeg': pitchDeg,
        'rollDeg': rollDeg,
        'width': width,
        'height': height,
        'fileSizeBytes': fileSizeBytes,
        'targetId': targetId,
        'row': row.id,
        'horizontalFovDeg': horizontalFovDeg,
        'verticalFovDeg': verticalFovDeg,
        'cameraOrientation': cameraOrientation,
        'fovSource': fovSource,
        'exposureLocked': exposureLocked,
        'meanLuminance': meanLuminance,
        'exposureInfo': exposureInfo,
        'angularVelocityDegPerSec': angularVelocityDegPerSec,
      };

  factory CapturedFrame.fromJson(Map<String, dynamic> json) => CapturedFrame(
        id: json['id'] as String,
        sequenceIndex: json['sequenceIndex'] as int,
        filePath: json['filePath'] as String,
        capturedAt: DateTime.parse(json['capturedAt'] as String),
        yawDeg: (json['yawDeg'] as num).toDouble(),
        pitchDeg: (json['pitchDeg'] as num).toDouble(),
        rollDeg: (json['rollDeg'] as num).toDouble(),
        width: (json['width'] as num).toInt(),
        height: (json['height'] as num).toInt(),
        fileSizeBytes: (json['fileSizeBytes'] as num).toInt(),
        targetId: json['targetId'] as String?,
        row: CaptureRow.fromId(json['row'] as String? ?? 'equator'),
        horizontalFovDeg:
            (json['horizontalFovDeg'] as num?)?.toDouble() ?? 54.0,
        verticalFovDeg: (json['verticalFovDeg'] as num?)?.toDouble() ?? 68.0,
        cameraOrientation: json['cameraOrientation'] as String? ??
            (((json['width'] as num?)?.toInt() ?? 0) >
                    ((json['height'] as num?)?.toInt() ?? 0)
                ? 'landscape'
                : 'portrait'),
        fovSource:
            json['fovSource'] as String? ?? 'documented_fallback_54x68',
        exposureLocked: json['exposureLocked'] as bool? ?? false,
        meanLuminance: (json['meanLuminance'] as num?)?.toDouble(),
        exposureInfo: Map<String, dynamic>.from(
          json['exposureInfo'] as Map? ?? const {},
        ),
        angularVelocityDegPerSec:
            (json['angularVelocityDegPerSec'] as num?)?.toDouble() ?? 0.0,
      );
}

enum SessionStatus {
  capturing,
  readyForProcessing,
  processing,
  completed,
  partialCompleted,
  failed,
  interrupted;

  static SessionStatus fromName(String name) {
    return SessionStatus.values.firstWhere(
      (s) => s.name == name,
      orElse: () => SessionStatus.interrupted,
    );
  }
}

/// Persistent capture session tracking immutable raw frames, capture profile, and lifecycle state.
class CaptureSession {
  const CaptureSession({
    required this.id,
    required this.mode,
    required this.createdAt,
    required this.updatedAt,
    required this.status,
    required this.frames,
    this.profile = CaptureEnvironmentProfile.largeIndoor,
    this.outputPanoramaId,
    this.lastError,
  });

  final String id;
  final CaptureMode mode;
  final CaptureEnvironmentProfile profile;
  final DateTime createdAt;
  final DateTime updatedAt;
  final SessionStatus status;
  final List<CapturedFrame> frames;
  final String? outputPanoramaId;
  final String? lastError;

  CaptureSession copyWith({
    CaptureMode? mode,
    CaptureEnvironmentProfile? profile,
    DateTime? updatedAt,
    SessionStatus? status,
    List<CapturedFrame>? frames,
    String? outputPanoramaId,
    String? lastError,
    bool clearLastError = false,
  }) {
    return CaptureSession(
      id: id,
      mode: mode ?? this.mode,
      profile: profile ?? this.profile,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
      status: status ?? this.status,
      frames: frames ?? this.frames,
      outputPanoramaId: outputPanoramaId ?? this.outputPanoramaId,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'mode': mode.id,
        'profile': profile.id,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'status': status.name,
        'frames': frames.map((f) => f.toJson()).toList(),
        'outputPanoramaId': outputPanoramaId,
        'lastError': lastError,
      };

  factory CaptureSession.fromJson(Map<String, dynamic> json) => CaptureSession(
        id: json['id'] as String,
        mode: CaptureMode.fromId(json['mode'] as String? ?? ''),
        profile: CaptureEnvironmentProfile.fromId(json['profile'] as String?),
        createdAt: DateTime.parse(json['createdAt'] as String),
        updatedAt: DateTime.parse(json['updatedAt'] as String),
        status: SessionStatus.fromName(json['status'] as String? ?? ''),
        frames: (json['frames'] as List<dynamic>? ?? const [])
            .map((e) => CapturedFrame.fromJson(e as Map<String, dynamic>))
            .toList(),
        outputPanoramaId: json['outputPanoramaId'] as String?,
        lastError: json['lastError'] as String?,
      );
}
