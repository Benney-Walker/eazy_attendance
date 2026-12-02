import 'package:eazy_attendance/core/storage/secure_storage_service.dart';

/// In-memory tokens for exercising ApiService's refresh-and-retry without the
/// platform keystore.
class TokenStorage extends SecureStorageService {
  TokenStorage({this.token, this.refreshToken});

  String? token;
  String? refreshToken;

  @override
  Future<String?> readToken() async => token;

  @override
  Future<String?> readRefreshToken() async => refreshToken;

  @override
  Future<void> updateAccessToken(String token) async => this.token = token;
}
