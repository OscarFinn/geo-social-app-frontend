import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

// ── In-memory token state ─────────────────────────────────────────────────────
// Written by auth_provider; read here without importing auth_provider (avoids
// circular deps: auth_provider → client, never the reverse).

String? _accessToken;
Future<String?> Function()? _refreshCallback;
void Function()? _sessionExpiredCallback;

void setAccessToken(String? token) => _accessToken = token;
void setRefreshCallback(Future<String?> Function()? cb) =>
    _refreshCallback = cb;
void setSessionExpiredCallback(void Function()? cb) =>
    _sessionExpiredCallback = cb;

// ── Single-flight refresh ─────────────────────────────────────────────────────
// Concurrent 401s from map polls share one refresh call; the rest queue on the
// same Completer and get the new token when it resolves.
Completer<String?>? _ongoingRefresh;

// ── Dio singleton ─────────────────────────────────────────────────────────────

final Dio dio =
    Dio(
        BaseOptions(
          baseUrl: dotenv.env['API_BASE_URL']!,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          contentType: Headers.jsonContentType,
        ),
      )
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (_accessToken != null) {
              options.headers['Authorization'] = 'Bearer $_accessToken';
            }
            handler.next(options);
          },
          onError: (error, handler) async {
            if (error.response?.statusCode != 401) {
              handler.next(error);
              return;
            }

            // Retry-once guard: a request that already came back through here after a
            // refresh must not trigger another refresh/retry, or a token that keeps
            // being rejected loops forever.
            if (error.requestOptions.extra['retriedAfterRefresh'] == true) {
              handler.next(error);
              return;
            }

            try {
              String? newToken;

              if (_ongoingRefresh != null) {
                // Another 401 is already driving a refresh — wait for its result.
                newToken = await _ongoingRefresh!.future;
              } else {
                final cb = _refreshCallback;
                if (cb == null) {
                  // No token to refresh (guest path); surface the 401 as-is.
                  handler.next(error);
                  return;
                }
                final completer = Completer<String?>();
                _ongoingRefresh = completer;
                try {
                  newToken = await cb();
                  completer.complete(newToken);
                } catch (e, _) {
                  completer.completeError(e);
                  rethrow;
                } finally {
                  _ongoingRefresh = null;
                }
              }

              if (newToken != null) {
                error.requestOptions.headers['Authorization'] =
                    'Bearer $newToken';
                error.requestOptions.extra['retriedAfterRefresh'] = true;
                final response = await dio.fetch(error.requestOptions);
                handler.resolve(response);
              } else {
                _sessionExpiredCallback?.call();
                handler.next(error);
              }
            } catch (_) {
              _sessionExpiredCallback?.call();
              handler.next(error);
            }
          },
        ),
      );
