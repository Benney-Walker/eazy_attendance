import 'dart:convert';

import 'package:dio/dio.dart';

import 'api_exception.dart';

/// Turns a backend response into the [ApiException] the UI shows, carrying the
/// backend's own error message whenever it sent one.
///
/// The backend answers errors in these shapes (see the `Backend` project doc,
/// §4.1):
/// - `{timestamp, status, error, message, path}` from `GlobalExceptionHandler`
///   and the access-denied handler; older endpoints send just `{message}`.
/// - Validation failures (400): `message` and `errors` are `{field: text}`
///   maps, so every field's text is shown.
/// - An expired or missing access token (401 from
///   `CustomAuthenticationEntryPoint`): the readable text ("Session expired.
///   Login again") is in `error`, while `message` holds Spring's internal
///   reason.
/// - A few endpoints answer with a plain string body.
///
/// The proxy in front of the backend answers 502/503/504 with an HTML page
/// when the backend isn't running. That isn't a backend message, so it is
/// treated like a connection failure.
abstract final class ApiErrorParser {
  /// Shown for a 401 that carries no message of its own.
  static const String sessionExpiredFallback =
      'Your session has expired. Please sign in again.';

  /// Longest plain-text body accepted as a message. Anything longer is a page
  /// or a stack trace, not something to show a teacher.
  static const int _maxPlainTextLength = 300;

  /// The backend's message in [data], or null when it sent none.
  static String? messageFrom(Object? data, {int? statusCode}) {
    if (data is Map) return _fromMap(data, statusCode);
    if (data is String) return _fromText(data, statusCode);
    return null;
  }

  /// The exception for a non-2xx [response]: the backend's message when there
  /// is one, otherwise [fallback] ([unauthorizedFallback] for a 401).
  static ApiException fromResponse(
    Response<dynamic> response, {
    required String fallback,
    String unauthorizedFallback = sessionExpiredFallback,
  }) {
    final status = response.statusCode ?? 0;
    final message = messageFrom(response.data, statusCode: status);

    if (status == 401) {
      return UnauthorizedException(message ?? unauthorizedFallback);
    }
    if (message == null && _isGatewayError(status)) {
      return const NetworkException();
    }
    return ServerException(message ?? fallback, status);
  }

  /// The exception for a request that failed in Dio. Requests normally fail
  /// here only when no response arrived (no network, timeout, DNS).
  static ApiException fromDioException(
    DioException e, {
    required String fallback,
  }) {
    final response = e.response;
    if (response != null) return fromResponse(response, fallback: fallback);
    if (e.type == DioExceptionType.cancel) return UnexpectedException(fallback);
    return const NetworkException();
  }

  static bool _isGatewayError(int status) =>
      status == 502 || status == 503 || status == 504;

  static String? _fromMap(Map<dynamic, dynamic> data, int? statusCode) {
    if (statusCode == 401) {
      // The entry point's readable text. A 401 from GlobalExceptionHandler
      // carries the plain reason phrase here instead, and its text in message.
      final error = _text(data['error']);
      if (error != null && error != 'Unauthorized') return error;
    }
    return _text(data['message']) ?? _text(data['errors']) ?? _text(data['body']);
  }

  static String? _fromText(String data, int? statusCode) {
    final text = data.trim();
    if (text.isEmpty) return null;

    // JSON sent with a non-JSON content type arrives as a string.
    if (text.startsWith('{')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) return _fromMap(decoded, statusCode);
      } on FormatException {
        // Not JSON after all; judged as plain text below.
      }
    }

    if (text.startsWith('<')) return null; // an HTML page, not the backend
    if (text.length > _maxPlainTextLength) return null;
    return text;
  }

  static String? _text(Object? value) {
    if (value is String) {
      final text = value.trim();
      return text.isEmpty ? null : text;
    }
    if (value is Map) return _join(value.values);
    if (value is Iterable) return _join(value);
    return null;
  }

  static String? _join(Iterable<Object?> values) {
    final parts = values.map(_text).whereType<String>().toSet();
    return parts.isEmpty ? null : parts.join('\n');
  }
}
