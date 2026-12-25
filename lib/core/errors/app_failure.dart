/// Typed failure hierarchy across MAZPHERE modules.
sealed class AppFailure implements Exception {
  const AppFailure({
    required this.code,
    required this.message,
    this.technicalDetails,
    this.isRecoverable = true,
  });

  final String code;
  final String message;
  final String? technicalDetails;
  final bool isRecoverable;

  @override
  String toString() => 'AppFailure($code): $message';
}

final class PermissionFailure extends AppFailure {
  const PermissionFailure({
    required super.code,
    required super.message,
    this.isPermanentlyDenied = false,
    super.technicalDetails,
  }) : super(isRecoverable: true);

  final bool isPermanentlyDenied;
}

final class CameraFailure extends AppFailure {
  const CameraFailure({
    required super.code,
    required super.message,
    super.technicalDetails,
    super.isRecoverable = true,
  });
}

final class StitchingFailure extends AppFailure {
  const StitchingFailure({
    required super.code,
    required super.message,
    required this.stage,
    this.diagnostics = const <String, dynamic>{},
    super.technicalDetails,
    super.isRecoverable = true,
  });

  final String stage;
  final Map<String, dynamic> diagnostics;
}

final class StorageFailure extends AppFailure {
  const StorageFailure({
    required super.code,
    required super.message,
    super.technicalDetails,
    super.isRecoverable = true,
  });
}
