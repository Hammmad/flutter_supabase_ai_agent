import 'package:supabase_flutter/supabase_flutter.dart';

/// An error with a message that is safe to show to the user.
///
/// Repositories catch Supabase errors and rethrow them as [AppException], so
/// pages never deal with Postgres error codes directly.
class AppException implements Exception {
  const AppException(this.message, {this.cause});

  final String message;

  /// The original error, kept for logging and debugging.
  final Object? cause;

  /// Turns any error from the Supabase client into an [AppException].
  factory AppException.from(Object error) {
    if (error is AppException) return error;
    if (error is AuthException) return AppException(error.message, cause: error);
    if (error is PostgrestException) {
      // Postgres error codes: https://www.postgresql.org/docs/current/errcodes-appendix.html
      final message = switch (error.code) {
        '23514' => 'That value is not allowed.', // check_violation
        '23503' => 'That item no longer exists.', // foreign_key_violation
        '23505' => 'That already exists.', // unique_violation
        '42501' => "You don't have permission to do that.", // insufficient_privilege
        'PGRST116' => 'Not found.', // .single() matched no rows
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
