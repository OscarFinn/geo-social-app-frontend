import 'package:dio/dio.dart';

import 'package:geo_social/core/codec/codec_error.dart';

/// The user-meaningful condition behind a raw exception — the single place
/// that classifies "why did this call fail" so the rest of the app can
/// exhaustively switch on a closed set of cases instead of re-deriving it at
/// every call site.
sealed class AppFailure {
  const AppFailure();

  /// Classifies [error]: a [DioException] is read by [DioException.type]
  /// first, then by HTTP status code for a `badResponse`; a
  /// [MapCodecException] maps to [Decode]; anything else falls to [Unknown].
  factory AppFailure.from(Object error) {
    if (error is DioException) return _fromDio(error);
    if (error is MapCodecException) return Decode(error);
    return Unknown(error);
  }

  static AppFailure _fromDio(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionError:
        return Offline(error);
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return TimedOut(error);
      case DioExceptionType.badResponse:
        final status = error.response?.statusCode;
        if (status == 401) return Unauthorized(error);
        if (status == 404) return NotFound(error);
        if (status != null && status >= 500) return ServerDown(error);
        return Unknown(error);
      case DioExceptionType.badCertificate:
      case DioExceptionType.cancel:
      case DioExceptionType.unknown:
        return Unknown(error);
    }
  }
}

/// No network connectivity reached the server at all.
class Offline extends AppFailure {
  const Offline(this.cause);
  final Object cause;
}

/// The request was sent but no response arrived within the deadline. Named
/// `TimedOut`, not `Timeout`, to avoid colliding with `package:test`'s
/// `Timeout` (pulled in transitively by `flutter_test` in every test file).
class TimedOut extends AppFailure {
  const TimedOut(this.cause);
  final Object cause;
}

/// The server responded with a 5xx — up but unable to serve the request.
class ServerDown extends AppFailure {
  const ServerDown(this.cause);
  final Object cause;
}

/// The server rejected the request as unauthenticated (401).
class Unauthorized extends AppFailure {
  const Unauthorized(this.cause);
  final Object cause;
}

/// The server responded 404 — the resource does not exist.
class NotFound extends AppFailure {
  const NotFound(this.cause);
  final Object cause;
}

/// The response body could not be parsed by the binary map codec.
class Decode extends AppFailure {
  const Decode(this.cause);
  final Object cause;
}

/// Anything that doesn't fit a more specific case.
class Unknown extends AppFailure {
  const Unknown(this.cause);
  final Object cause;
}
