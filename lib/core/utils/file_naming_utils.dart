import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

/// Generates collision-free, human-readable identifiers and filenames.
abstract final class FileNamingUtils {
  static const Uuid _uuid = Uuid();
  static final DateFormat _timestampFormat = DateFormat('yyyyMMdd_HHmmss');

  static String generateSessionId([DateTime? now]) {
    final ts = _timestampFormat.format((now ?? DateTime.now()).toUtc());
    final shortId = _uuid.v4().substring(0, 8);
    return 'sess_${ts}_$shortId';
  }

  static String generateFrameId() => 'frm_${_uuid.v4().substring(0, 12)}';

  static String generatePanoramaId([DateTime? now]) {
    final ts = _timestampFormat.format((now ?? DateTime.now()).toUtc());
    final shortId = _uuid.v4().substring(0, 8);
    return 'pano_${ts}_$shortId';
  }

  static String generateFrameFilename({
    required int sequenceIndex,
    required String rowLabel,
    String extension = 'jpg',
  }) {
    final seq = sequenceIndex.toString().padLeft(3, '0');
    final safeRow = sanitizeToken(rowLabel);
    final shortId = _uuid.v4().substring(0, 6);
    return 'frame_${seq}_${safeRow}_$shortId.$extension';
  }

  static String generatePanoramaFilename({
    required String panoramaId,
    required bool isEquirectangular,
    String extension = 'jpg',
  }) {
    final prefix = isEquirectangular ? 'mazphere_eq' : 'mazphere_crop';
    return '${prefix}_${sanitizeToken(panoramaId)}.$extension';
  }

  static String sanitizeToken(String raw) {
    final cleaned = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]'), '_');
    return cleaned.isEmpty ? 'item' : cleaned;
  }
}
