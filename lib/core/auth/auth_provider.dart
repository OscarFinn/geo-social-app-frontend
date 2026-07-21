import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:geo_social/core/auth/auth_api.dart' as auth_api;
import 'package:geo_social/core/network/client.dart' as client;

class AuthState {
  const AuthState({required this.accessToken, required this.userId});

  /// Short-lived access token held in memory only; never written to storage.
  final String accessToken;
  final String userId;
}

/// Fires (goes true) when the refresh token is found revoked/expired
/// mid-session. Distinct from [authProvider] going null — which also happens
/// on intentional logout — so the UI can show a "session expired" prompt.
/// Reset to false after the UI has handled it.
class _SessionExpiredNotifier extends Notifier<bool> {
  @override
  bool build() => false;
  void fire() => state = true;
  void reset() => state = false;
}

final sessionExpiredProvider = NotifierProvider<_SessionExpiredNotifier, bool>(
  _SessionExpiredNotifier.new,
  name: 'sessionExpired',
);

class AuthNotifier extends Notifier<AuthState?> {
  static const _storage = FlutterSecureStorage();
  static const _keyRefresh = 'refresh_token';
  static const _keyUserId = 'user_id';

  @override
  AuthState? build() {
    client.setRefreshCallback(_refreshTokens);
    client.setSessionExpiredCallback(markSessionExpired);
    ref.onDispose(() {
      client.setRefreshCallback(null);
      client.setSessionExpiredCallback(null);
      client.setAccessToken(null);
    });
    _restore();
    return null;
  }

  Future<void> _restore() async {
    final rt = await _storage.read(key: _keyRefresh);
    final uid = await _storage.read(key: _keyUserId);
    if (rt == null || uid == null) return;
    try {
      final result = await auth_api.refresh(rt);
      await persistTokens(
        result.accessToken,
        result.refreshToken,
        result.userId,
      );
    } catch (_) {
      // Refresh failed on restore — stored session is stale; start as guest.
      await _storage.delete(key: _keyRefresh);
      await _storage.delete(key: _keyUserId);
    }
  }

  Future<String?> _refreshTokens() async {
    final rt = await _storage.read(key: _keyRefresh);
    if (rt == null) return null;
    final result = await auth_api.refresh(rt);
    await persistTokens(
      result.accessToken,
      result.refreshToken,
      state?.userId ?? result.userId,
    );
    return result.accessToken;
  }

  /// Called by the Dio interceptor when a token refresh attempt fails, and
  /// also available in tests to drive the session-expired state directly.
  void markSessionExpired() {
    _storage.delete(key: _keyRefresh);
    _storage.delete(key: _keyUserId);
    client.setAccessToken(null);
    state = null;
    ref.read(sessionExpiredProvider.notifier).fire();
  }

  Future<void> login(String email, String password) async {
    final result = await auth_api.login(email, password);
    await persistTokens(result.accessToken, result.refreshToken, result.userId);
  }

  Future<void> register(String username, String email, String password) async {
    final result = await auth_api.register(username, email, password);
    await persistTokens(result.accessToken, result.refreshToken, result.userId);
  }

  Future<void> logout() async {
    final rt = await _storage.read(key: _keyRefresh);
    if (rt != null) {
      try {
        await auth_api.logout(rt);
      } catch (_) {
        // Best-effort: clear local state regardless.
      }
    }
    await _storage.delete(key: _keyRefresh);
    await _storage.delete(key: _keyUserId);
    client.setAccessToken(null);
    state = null;
  }

  /// Persists tokens and transitions to authenticated state.
  /// Named without a leading underscore so test subclasses can call it
  /// directly to drive the provider into an authenticated state.
  Future<void> persistTokens(
    String accessToken,
    String refreshToken,
    String userId,
  ) async {
    await _storage.write(key: _keyRefresh, value: refreshToken);
    await _storage.write(key: _keyUserId, value: userId);
    client.setAccessToken(accessToken);
    state = AuthState(accessToken: accessToken, userId: userId);
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState?>(
  AuthNotifier.new,
  name: 'auth',
);

// Derived read-only bool kept here (alongside authProvider) so router and
// tests can depend on it without importing the full AuthState.
final isAuthenticatedProvider = Provider<bool>(
  (ref) => ref.watch(authProvider) != null,
  name: 'isAuthenticated',
);
