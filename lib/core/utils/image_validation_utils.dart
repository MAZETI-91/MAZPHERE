import 'dart:io';

import 'package:image/image.dart' as img;

import '../constants/app_constants.dart';

/// Result of validating a single source or output image file.
class ImageValidationResult {
  const ImageValidationResult({
    required this.isValid,
    required this.filePath,
    this.width = 0,
    this.height = 0,
    this.fileSizeBytes = 0,
    this.format = 'unknown',
    this.errorReason,
  });

  final bool isValid;
  final String filePath;
  final int width;
  final int height;
  final int fileSizeBytes;
  final String format;
  final String? errorReason;
}

/// Validates image integrity, format, and dimensions before processing or export.
abstract final class ImageValidationUtils {
  static Future<ImageValidationResult> validateImageFile(
    String filePath, {
    int minWidth = AppConstants.minImageDimensionPx,
    int minHeight = AppConstants.minImageDimensionPx,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      return ImageValidationResult(
        isValid: false,
        filePath: filePath,
        errorReason: 'File does not exist.',
      );
    }

    final sizeBytes = await file.length();
    if (sizeBytes <= 0) {
      return ImageValidationResult(
        isValid: false,
        filePath: filePath,
        fileSizeBytes: sizeBytes,
        errorReason: 'Image file is empty (0 bytes).',
      );
    }

    try {
      final bytes = await file.readAsBytes();
      final format = detectFormatFromBytes(bytes);
      if (format == 'unknown') {
        return ImageValidationResult(
          isValid: false,
          filePath: filePath,
          fileSizeBytes: sizeBytes,
          format: format,
          errorReason: 'Unsupported or corrupted image header.',
        );
      }

      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        return ImageValidationResult(
          isValid: false,
          filePath: filePath,
          fileSizeBytes: sizeBytes,
          format: format,
          errorReason: 'Failed to decode image pixel data.',
        );
      }

      if (decoded.width < minWidth || decoded.height < minHeight) {
        return ImageValidationResult(
          isValid: false,
          filePath: filePath,
          width: decoded.width,
          height: decoded.height,
          fileSizeBytes: sizeBytes,
          format: format,
          errorReason:
              'Image dimensions (${decoded.width}x${decoded.height}) are below minimum (${minWidth}x$minHeight).',
        );
      }

      return ImageValidationResult(
        isValid: true,
        filePath: filePath,
        width: decoded.width,
        height: decoded.height,
        fileSizeBytes: sizeBytes,
        format: format,
      );
    } catch (e) {
      return ImageValidationResult(
        isValid: false,
        filePath: filePath,
        fileSizeBytes: sizeBytes,
        errorReason: 'Exception decoding image: $e',
      );
    }
  }

  /// Inspects file magic bytes to identify supported image formats.
  static String detectFormatFromBytes(List<int> bytes) {
    if (bytes.length < 4) return 'unknown';
    // JPEG: FF D8 FF
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return 'jpeg';
    }
    // PNG: 89 50 4E 47
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    // WebP: RIFF....WEBP
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
    return 'unknown';
  }
}
