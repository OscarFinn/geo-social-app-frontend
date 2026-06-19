import 'package:geo_social/core/network/client.dart';

Future<({String token, String userId})> login(String email, String password) async {
  final response = await dio.post('/auth/login', data: {
    'email': email,
    'password': password,
  });
  return (
    token: response.data['token'] as String,
    userId: response.data['user_id'] as String,
  );
}

Future<({String token, String userId})> register(
    String username, String email, String password) async {
  final response = await dio.post('/auth/register', data: {
    'username': username,
    'email': email,
    'password': password,
  });
  return (
    token: response.data['token'] as String,
    userId: response.data['user_id'] as String,
  );
}
