import 'dart:async';

import 'package:dio/dio.dart';

import '../config/api_config.dart';
import '../storage/secure_storage_service.dart';
import 'api_error_parser.dart';
import 'token_refresh_outcome.dart';

class ApiService {
  /// [httpClientAdapter] replaces the transport of both clients (tests).
  ApiService(this._storage, {HttpClientAdapter? httpClientAdapter})
      : _dio = Dio(_baseOptions),
        _refreshDio = Dio(_baseOptions) {
    if (httpClientAdapter != null) {
      _dio.httpClientAdapter = httpClientAdapter;
      _refreshDio.httpClientAdapter = httpClientAdapter;
    }
    _dio.interceptors.add(
      QueuedInterceptorsWrapper(
        onRequest: _attachAuthHeaders,
        onResponse: _onResponse,
      ),
    );
  }

  final SecureStorageService _storage;
  final Dio _dio;

  /// Called once when the session can't be renewed because the backend
  /// refused the refresh token, with the backend's message for the login
  /// screen (e.g. "Session expired. Login again").
  void Function(String message)? onSessionExpired;
  bool _sessionExpiredFired = false;

  Future<TokenRefreshOutcome>? _refreshInFlight;

  /// Bare client (no interceptors) for the refresh call and the replay after
  /// it, so they don't queue behind the 401 being handled.
  final Dio _refreshDio;

  Dio get client => _dio;

  /// Re-arm the session-expired guard after a fresh login.
  void resetSessionGuard() => _sessionExpiredFired = false;

  static final BaseOptions _baseOptions = BaseOptions(
    baseUrl: ApiConfig.baseApi,
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(seconds: 20),
    sendTimeout: const Duration(seconds: 20),
    // We validate status codes ourselves so non-2xx responses don't throw
    // before we can read the server's error body / handle 401.
    validateStatus: (_) => true,
    headers: {'Content-Type': 'application/json'},
  );

  /// Attaches auth headers when a token is present, unless the request opts out
  /// via `extra['requiresAuth'] == false` (the login and refresh calls).
  Future<void> _attachAuthHeaders(
      RequestOptions options,
      RequestInterceptorHandler handler,
      ) async {
    final requiresAuth = options.extra['requiresAuth'] != false;
    if (requiresAuth) {
      final token = await _storage.readToken();

      if (token != null && token.isNotEmpty) {
        options.headers['Authorization'] = 'Bearer $token';
      }
    }
    handler.next(options);
  }

  /// On a 401 from an authenticated request, try to refresh + retry once.
  /// The login/refresh calls themselves (requiresAuth == false) are exempt, so
  /// a wrong-password 401 stays a normal login error.
  Future<void> _onResponse(
      Response response,
      ResponseInterceptorHandler handler,
      ) async {
    final options = response.requestOptions;
    final requiresAuth = options.extra['requiresAuth'] != false;
    final alreadyRetried = options.extra['__retried'] == true;

    if (response.statusCode != 401 || !requiresAuth || alreadyRetried) {
      handler.next(response);
      return;
    }

    // Attempt a token refresh (shared across concurrent 401s).
    switch (await _refreshAccessToken()) {
      case TokenRefreshOutcome.refreshed:
        break;
      case TokenRefreshOutcome.rejected:
        // The session is genuinely over. Sign out with the backend's own
        // words from this 401, and let it propagate to the caller.
        _fireSessionExpired(
          ApiErrorParser.messageFrom(response.data, statusCode: 401) ??
              ApiErrorParser.sessionExpiredFallback,
        );
        handler.next(response);
        return;
      case TokenRefreshOutcome.unavailable:
        // The session may still be valid, so don't sign out. Report it as a
        // connection failure: screens fall back to the cache and queued
        // uploads retry later.
        handler.reject(DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
          error: 'Could not reach the server to renew the session.',
        ));
        return;
    }

    try {
      final newToken = await _storage.readToken();

      final retryHeaders = Map<String, dynamic>.from(options.headers)
        ..['Authorization'] = 'Bearer $newToken';

      final retryOptions = Options(
        method: options.method,
        headers: retryHeaders,
        responseType: options.responseType,
        contentType: options.contentType,
        sendTimeout: options.sendTimeout,
        receiveTimeout: options.receiveTimeout,
        extra: Map<String, dynamic>.from(options.extra)..['__retried'] = true,
        validateStatus: options.validateStatus,
      );
      final retried = await _refreshDio.request<dynamic>(
        options.path,
        data: options.data,
        queryParameters: options.queryParameters,
        options: retryOptions,
      );
      handler.resolve(retried);
    } on DioException catch (e) {
      if (e.response != null) {
        handler.next(e.response!);
      } else {
        handler.reject(e);
      }
    }
  }

  /// Refresh the access token using the stored refresh token. Single-flight:
  /// concurrent callers share one in-flight refresh.
  Future<TokenRefreshOutcome> _refreshAccessToken() {
    return _refreshInFlight ??= _doRefresh().whenComplete(() {
      _refreshInFlight = null;
    });
  }

  Future<TokenRefreshOutcome> _doRefresh() async {
    final refreshToken = await _storage.readRefreshToken();
    if (refreshToken == null || refreshToken.isEmpty) {
      return TokenRefreshOutcome.rejected;
    }

    try {
      final resp = await _refreshDio.post<dynamic>(
        ApiConfig.refreshToken,
        data: {'refreshToken': refreshToken},
        options: Options(extra: const {'requiresAuth': false}),
      );
      final status = resp.statusCode ?? 0;
      if (status >= 200 && status < 300) {
        final data = resp.data;
        final newToken =
            (data is Map ? data['authToken'] : null)?.toString() ?? '';
        if (newToken.isEmpty) return TokenRefreshOutcome.rejected;
        await _storage.updateAccessToken(newToken);
        return TokenRefreshOutcome.refreshed;
      }
      // 4xx: the backend refused the refresh token (401 "Invalid refresh
      // token", or 404 when the staff account is gone). A 5xx or the proxy's
      // error page says nothing about the token.
      return status >= 400 && status < 500
          ? TokenRefreshOutcome.rejected
          : TokenRefreshOutcome.unavailable;
    } on DioException {
      // Network failure during refresh: a transient drop must not sign the
      // teacher out.
      return TokenRefreshOutcome.unavailable;
    }
  }

  void _fireSessionExpired(String message) {
    if (_sessionExpiredFired) return;
    _sessionExpiredFired = true;
    onSessionExpired?.call(message);
  }
}

/// Convenience [Options] builder for endpoints that must NOT carry auth headers
/// (staff-login and refresh-token, which run without/around the access token).
Options noAuth() => Options(extra: const {'requiresAuth': false});