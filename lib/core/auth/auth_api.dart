import 'package:geo_social/core/network/client.dart';

typedef AuthResult = ({String accessToken, String refreshToken, String userId});

Future<AuthResult> login(String email, String password) async {
  final response = await dio.post('/auth/login', data: {
    'email': email,
    'password': password,
  });
  return _parse(response.data);
}

Future<AuthResult> register(String username, String email, String password) async {
  final response = await dio.post('/auth/register', data: {
    'username': username,
    'email': email,
    'password': password,
  });
  return _parse(response.data);
}

Future<AuthResult> refresh(String refreshToken) async {
  final response = await dio.post('/auth/refresh', data: {
    'refresh_token': refreshToken,
  });
  return _parse(response.data);
}

Future<void> logout(String refreshToken) async {
  await dio.post('/auth/logout', data: {'refresh_token': refreshToken});
}

AuthResult _parse(dynamic data) => (
      accessToken: data['access_token'] as String,
      refreshToken: data['refresh_token'] as String,
      userId: data['user_id'] as String,
    );
