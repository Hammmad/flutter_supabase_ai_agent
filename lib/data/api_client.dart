import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/supabase_config.dart';

/// An error response from our API: `{ "error": { "code", "message" } }`.
class ApiException implements Exception {
  const ApiException(this.statusCode, this.code, this.message);

  final int statusCode;
  final String code;
  final String message;

  @override
  String toString() => 'ApiException($statusCode $code: $message)';
}

/// Talks to the `api` Edge Function (`/v1`). This is the only class in the
/// app that knows about HTTP; repositories call it and get JSON back.
class ApiClient {
  ApiClient(this._auth, {http.Client? httpClient, String? baseUrl})
    : _http = httpClient ?? http.Client(),
      _baseUrl = baseUrl ?? '${SupabaseConfig.url}/functions/v1/api/v1';

  final GoTrueClient _auth;
  final http.Client _http;
  final String _baseUrl;

  static const _timeout = Duration(seconds: 20);

  Future<Map<String, dynamic>?> get(String path) => _send('GET', path);

  Future<Map<String, dynamic>?> post(String path, Object body) =>
      _send('POST', path, body);

  Future<Map<String, dynamic>?> patch(String path, Object body) =>
      _send('PATCH', path, body);

  Future<void> delete(String path) => _send('DELETE', path);

  Future<Map<String, dynamic>?> _send(
    String method,
    String path, [
    Object? body,
  ]) async {
    final request = http.Request(method, Uri.parse('$_baseUrl$path'))
      ..headers['content-type'] = 'application/json';

    final token = await _accessToken();
    if (token != null) request.headers['authorization'] = 'Bearer $token';
    if (body != null) request.body = jsonEncode(body);

    final response = await http.Response.fromStream(
      await _http.send(request).timeout(_timeout),
    );

    final json = _decode(response.body);
    if (response.statusCode >= 200 && response.statusCode < 300) return json;

    // Our error format. Anything else (a gateway page, plain text) still
    // becomes an ApiException with a generic code.
    final error = json?['error'] as Map<String, dynamic>?;
    throw ApiException(
      response.statusCode,
      error?['code'] as String? ?? 'error',
      error?['message'] as String? ?? 'Request failed',
    );
  }

  /// The current access token, refreshed first if it has expired (for
  /// example after the app was in the background for over an hour).
  Future<String?> _accessToken() async {
    final session = _auth.currentSession;
    if (session == null) return null;
    if (!session.isExpired) return session.accessToken;
    final refreshed = await _auth.refreshSession();
    return refreshed.session?.accessToken;
  }

  static Map<String, dynamic>? _decode(String body) {
    if (body.isEmpty) return null;
    try {
      final value = jsonDecode(body);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }
}
