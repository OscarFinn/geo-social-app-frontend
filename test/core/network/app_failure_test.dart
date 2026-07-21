import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/codec/codec_error.dart';
import 'package:geo_social/core/network/app_failure.dart';

DioException _dioError({required DioExceptionType type, int? statusCode}) {
  final requestOptions = RequestOptions(path: '/map');
  final response = statusCode == null
      ? null
      : Response(requestOptions: requestOptions, statusCode: statusCode);
  return DioException(
    requestOptions: requestOptions,
    type: type,
    response: response,
  );
}

void main() {
  group('AppFailure.from', () {
    test('connectionError maps to Offline', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.connectionError),
      );
      expect(failure, isA<Offline>());
    });

    test('connectionTimeout maps to TimedOut', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.connectionTimeout),
      );
      expect(failure, isA<TimedOut>());
    });

    test('sendTimeout maps to TimedOut', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.sendTimeout),
      );
      expect(failure, isA<TimedOut>());
    });

    test('receiveTimeout maps to TimedOut', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.receiveTimeout),
      );
      expect(failure, isA<TimedOut>());
    });

    test('badResponse with 401 maps to Unauthorized', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.badResponse, statusCode: 401),
      );
      expect(failure, isA<Unauthorized>());
    });

    test('badResponse with 404 maps to NotFound', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.badResponse, statusCode: 404),
      );
      expect(failure, isA<NotFound>());
    });

    test('badResponse with 500 maps to ServerDown', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.badResponse, statusCode: 500),
      );
      expect(failure, isA<ServerDown>());
    });

    test('badResponse with 503 maps to ServerDown', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.badResponse, statusCode: 503),
      );
      expect(failure, isA<ServerDown>());
    });

    test('badResponse with an unmapped status maps to Unknown', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.badResponse, statusCode: 418),
      );
      expect(failure, isA<Unknown>());
    });

    test('badCertificate maps to Unknown', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.badCertificate),
      );
      expect(failure, isA<Unknown>());
    });

    test('cancel maps to Unknown', () {
      final failure = AppFailure.from(_dioError(type: DioExceptionType.cancel));
      expect(failure, isA<Unknown>());
    });

    test('unknown DioExceptionType maps to Unknown', () {
      final failure = AppFailure.from(
        _dioError(type: DioExceptionType.unknown),
      );
      expect(failure, isA<Unknown>());
    });

    test('MapCodecException maps to Decode', () {
      final failure = AppFailure.from(const MapCodecException('bad varint'));
      expect(failure, isA<Decode>());
    });

    test('an arbitrary object maps to Unknown', () {
      final failure = AppFailure.from(StateError('boom'));
      expect(failure, isA<Unknown>());
    });
  });
}
