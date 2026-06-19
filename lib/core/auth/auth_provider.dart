import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:geo_social/core/auth/auth_api.dart' as auth_api;

class AuthState {
  const AuthState({required this.token, required this.userId});
  final String token;
  final String userId;
}

class AuthNotifier extends Notifier<AuthState?> {
  static const _storage = FlutterSecureStorage();

  @override
  AuthState? build() {
    _restore();
    return null;
  }

  Future<void> _restore() async {
    final token = await _storage.read(key: 'jwt');
    final userId = await _storage.read(key: 'user_id');
    if (token != null && userId != null) {
      state = AuthState(token: token, userId: userId);
    }
  }

  Future<void> login(String email, String password) async {
    final result = await auth_api.login(email, password);
    await _persist(result.token, result.userId);
  }

  Future<void> register(String username, String email, String password) async {
    final result = await auth_api.register(username, email, password);
    await _persist(result.token, result.userId);
  }

  Future<void> logout() async {
    await _storage.delete(key: 'jwt');
    await _storage.delete(key: 'user_id');
    state = null;
  }

  Future<void> _persist(String token, String userId) async {
    await _storage.write(key: 'jwt', value: token);
    await _storage.write(key: 'user_id', value: userId);
    state = AuthState(token: token, userId: userId);
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState?>(AuthNotifier.new, name: 'auth');
