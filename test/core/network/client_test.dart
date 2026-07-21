import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/network/client.dart';

/// Returns a canned [ResponseBody] for whatever the request carries — lets a
/// test drive the 401→refresh→retry path without a network.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.onFetch);
  final ResponseBody Function(RequestOptions options) onFetch;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => onFetch(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _resp(int status) => ResponseBody.fromString(
  '{}',
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => dotenv.load(fileName: '.env'));

  setUp(() {
    setAccessToken('old');
    setRefreshCallback(null);
    setSessionExpiredCallback(null);
  });

  test(
    'concurrent 401s share one refresh (single-flight), then all retry',
    () async {
      var refreshCalls = 0;
      setRefreshCallback(() async {
        refreshCalls++;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        setAccessToken('new'); // real refresh updates the in-memory token
        return 'new';
      });
      dio.httpClientAdapter = _FakeAdapter(
        (o) => _resp(o.headers['Authorization'] == 'Bearer new' ? 200 : 401),
      );

      final responses = await Future.wait([
        dio.get<dynamic>('/a'),
        dio.get<dynamic>('/b'),
        dio.get<dynamic>('/c'),
      ]);

      expect(responses.every((r) => r.statusCode == 200), isTrue);
      expect(refreshCalls, 1);
    },
  );

  test(
    'retry-once guard: a still-401 retried request refreshes once, no loop',
    () async {
      var refreshCalls = 0;
      setRefreshCallback(() async {
        refreshCalls++;
        return 'new';
      });
      dio.httpClientAdapter = _FakeAdapter((_) => _resp(401)); // always rejects

      await expectLater(dio.get<dynamic>('/a'), throwsA(isA<DioException>()));
      expect(refreshCalls, 1);
    },
  );

  test('refresh returning null surfaces session-expired', () async {
    setRefreshCallback(() async => null);
    var expired = false;
    setSessionExpiredCallback(() => expired = true);
    dio.httpClientAdapter = _FakeAdapter((_) => _resp(401));

    await expectLater(dio.get<dynamic>('/a'), throwsA(isA<DioException>()));
    expect(expired, isTrue);
  });
}
