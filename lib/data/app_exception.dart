import 'package:supabase_flutter/supabase_flutter.dart';

import 'api_client.dart';

/// An error with a message that is safe to show to the user.
///
/// Repositories catch every error and rethrow it as [AppException], so pages
/// and cubits never deal with HTTP status codes or Auth errors directly.
class AppException implements Exception {
  const AppException(this.message, {this.cause});

  final String message;

  /// The original error, kept for logging and debugging.
  final Object? cause;

  /// Turns any error from the API client or Supabase Auth into an
  /// [AppException].
  factory AppException.from(Object error) {
    if (error is AppException) return error;
    if (error is AuthException) return AppException(error.message, cause: error);
    if (error is ApiException) {
      final message = switch (error.statusCode) {
        400 => 'That value is not allowed.',
        401 => 'Your session has expired. Sign in again.',
        403 => "You don't have permission to do that.",
        404 => 'Not found.',
        409 => 'That already exists.',
        _ => 'Something went wrong. Try again.',
      };
      return AppException(message, cause: error);
    }
    return AppException("Couldn't reach the server. Try again.", cause: error);
  }

  @override
  String toString() => 'AppException($message, cause: $cause)';
}

/// Runs [action] and converts any error it throws into an [AppException].
Future<T> guard<T>(Future<T> Function() action) async {
  try {
    return await action();
  } catch (e) {
    throw AppException.from(e);
  }
}
