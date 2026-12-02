import 'package:dio/dio.dart';

import '../../../core/config/api_config.dart';
import '../../../core/network/api_error_parser.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/api_service.dart';
import '../../../core/storage/secure_storage_service.dart';
import 'auth_models.dart';

class AuthRepository {
  AuthRepository(this._api, this._storage);

  final ApiService _api;
  final SecureStorageService _storage;

  /// Authenticate and persist the session. Returns the staff name on success;
  /// throws a typed [ApiException] on failure.
  Future<String> login({
    required String staffId,
    required String password,
  }) async {
    final request = LoginRequest(staffId: staffId, password: password);

    final Response<dynamic> response;
    try {
      response = await _api.client.post(
        ApiConfig.staffLogin,
        data: request.toJson(),
        options: noAuth(),
      );
    } on DioException catch (e) {
      throw ApiErrorParser.fromDioException(e, fallback: _signInFailed);
    }

    final status = response.statusCode ?? 0;
    final body = _asMap(response.data);

    if (status >= 200 && status < 300) {
      final parsed = LoginResponse.fromJson(body);
      if (parsed.authToken.isEmpty) {
        throw const UnexpectedException('Login succeeded but no token was returned.');
      }
      await _storage.saveAuth(
        token: parsed.authToken,
        refreshToken: parsed.refreshToken,
        staffName: parsed.staffName,
        // The login response no longer carries staffId, so remember the ID
        // the teacher signed in with (it is the login identity).
        staffId: parsed.staffId.isNotEmpty ? parsed.staffId : staffId,
        institutionName: parsed.institutionName,
      );
      return parsed.staffName;
    }

    // Show the backend's own reason: "Invalid ID or password", "You are not
    // allowed to access the system! Contact your admin", validation messages…
    throw ApiErrorParser.fromResponse(
      response,
      fallback: _signInFailed,
      unauthorizedFallback: 'Invalid credentials.',
    );
  }

  static const String _signInFailed = 'Sign in failed. Please try again.';

  /// Clear the stored session (logout, or a 401 elsewhere in the app).
  Future<void> logout() => _storage.clear();

  /// Whether a session token is currently stored (drives auto-login).
  Future<bool> hasSession() => _storage.hasSession();

  Future<String?> currentStaffName() => _storage.readStaffName();

  /// The remembered staffId for pre-filling the login form (persists across
  /// logout). Only the staffId is stored — never the password.
  Future<String?> rememberedStaffId() => _storage.readRememberedStaffId();

  /// The institution name captured at login (or null).
  Future<String?> institutionName() => _storage.readInstitutionName();

  // ── helpers ──

  Map<String, dynamic> _asMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return data.map((k, v) => MapEntry(k.toString(), v));
    return const {};
  }
}
