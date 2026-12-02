import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/core_providers.dart';
import '../data/auth_repository.dart';

// ── Repository provider ─────────────────────────────────────────────────────

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(
    ref.watch(apiServiceProvider),
    ref.watch(secureStorageProvider),
  );
});

// ── Auth state ──────────────────────────────────────────────────────────────

/// High-level authentication status for the whole app.
enum AuthStatus { unknown, authenticated, unauthenticated }

class AuthState {
  const AuthState({
    required this.status,
    this.staffName,
    this.institutionName,
    this.notice,
  });

  final AuthStatus status;
  final String? staffName;
  final String? institutionName;

  /// Why the teacher was signed out automatically, in the backend's words
  /// (e.g. "Session expired. Login again"). Shown on the login screen.
  final String? notice;

  const AuthState.unknown()
      : status = AuthStatus.unknown,
        staffName = null,
        institutionName = null,
        notice = null;

  AuthState copyWith({
    AuthStatus? status,
    String? staffName,
    String? institutionName,
    String? notice,
  }) =>
      AuthState(
        status: status ?? this.status,
        staffName: staffName ?? this.staffName,
        institutionName: institutionName ?? this.institutionName,
        notice: notice ?? this.notice,
      );
}

class AuthController extends AsyncNotifier<AuthState> {
  AuthRepository get _repo => ref.read(authRepositoryProvider);

  @override
  Future<AuthState> build() async {

    ref.read(apiServiceProvider).onSessionExpired = _handleSessionExpired;

    return _restoreSession();
  }

  void _handleSessionExpired(String message) {
    _sessionExpiredLogout(message);
  }

  Future<void> _sessionExpiredLogout(String message) async {
    await _repo.logout(); // clears tokens
    state = AsyncData(
      AuthState(status: AuthStatus.unauthenticated, notice: message),
    );
  }

  Future<AuthState> _restoreSession() async {
    final hasSession = await _repo.hasSession();
    if (!hasSession) {
      return const AuthState(status: AuthStatus.unauthenticated);
    }
    final name = await _repo.currentStaffName();
    final institutionName = await _repo.institutionName();
    return AuthState(status: AuthStatus.authenticated, staffName: name, institutionName: institutionName);
  }

  Future<String?> rememberedStaffId() => _repo.rememberedStaffId();

  /// Attempt a login. On success, flips global state to authenticated.
  Future<void> login({
    required String staffId,
    required String password,
  }) async {
    final previousStaffId = await _repo.rememberedStaffId();
    final staffName = await _repo.login(staffId: staffId, password: password);
    final institutionName = await _repo.institutionName();

    // A different teacher on the same device must not see the previous
    // teacher's cached classes, rosters or selections (offline especially).
    if (previousStaffId != null &&
        previousStaffId.isNotEmpty &&
        previousStaffId != staffId) {
      try {
        await ref.read(appDatabaseProvider).clearCachedClassData();
      } catch (e) {
        // Not fatal: the next online refresh replaces the cache anyway.
        debugPrint('Could not clear previous account cache: $e');
      }
    }

    ref.read(apiServiceProvider).resetSessionGuard();
    state = AsyncData(
      AuthState(status: AuthStatus.authenticated, staffName: staffName, institutionName: institutionName),
    );
  }

  /// Clear the session and return to the unauthenticated state.
  Future<void> logout() async {
    await _repo.logout();
    ref.read(apiServiceProvider).resetSessionGuard();
    state = const AsyncData(AuthState(status: AuthStatus.unauthenticated));
  }
}

final authControllerProvider =
AsyncNotifierProvider<AuthController, AuthState>(AuthController.new);