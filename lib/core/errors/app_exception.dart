/// Typed domain exception hierarchy for clean UX error presentation.
class AppException implements Exception {
  final String message;
  final String? details;
  final AppErrorType type;

  const AppException(
    this.message, {
    this.details,
    this.type = AppErrorType.unknown,
  });

  @override
  String toString() => details != null ? '$message ($details)' : message;
}

enum AppErrorType {
  missingApiKey,
  network,
  rateLimit,
  serviceUnavailable,
  aiParsing,
  notFound,
  githubAuth,
  githubConflict,
  permissionDenied,
  storage,
  validation,
  unknown,
}
