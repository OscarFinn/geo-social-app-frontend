import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/patina_tiles.dart';

/// Fakes the wire: every request returns a deterministic byte payload
/// derived from the requested path, so a test can assert both "was this
/// tile actually re-requested" (via [requestedPaths]) and "did the fetcher
/// hand back what the network sent" without a real MapTiler call.
class _FixtureAdapter implements HttpClientAdapter {
  _FixtureAdapter({this.gzip = false});

  final bool gzip;
  final List<String> requestedPaths = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestedPaths.add(options.path);
    final raw = Uint8List.fromList(utf8.encode(options.path));
    final bytes = gzip ? Uint8List.fromList(GZipCodec().encode(raw)) : raw;
    return ResponseBody.fromBytes(bytes, 200);
  }

  @override
  void close({bool force = false}) {}
}

Dio _dioWith(HttpClientAdapter adapter) => Dio()..httpClientAdapter = adapter;

void main() {
  test('fetches the MapTiler v3 .pbf URL for the given z/x/y/apiKey', () async {
    final adapter = _FixtureAdapter();
    final fetcher = PatinaTileFetcher(dio: _dioWith(adapter));

    await fetcher.tileBytes(14, 100, 200, apiKey: 'test-key');

    expect(adapter.requestedPaths.single, contains('/tiles/v3/14/100/200.pbf'));
    expect(adapter.requestedPaths.single, contains('key=test-key'));
  });

  test(
    'returns raw bytes unchanged when the response is not gzipped',
    () async {
      final adapter = _FixtureAdapter();
      final fetcher = PatinaTileFetcher(dio: _dioWith(adapter));

      final bytes = await fetcher.tileBytes(14, 1, 2, apiKey: 'k');

      expect(bytes, utf8.encode(adapter.requestedPaths.single));
    },
  );

  test('gzip-magic-byte responses are sniffed and decoded', () async {
    final adapter = _FixtureAdapter(gzip: true);
    final fetcher = PatinaTileFetcher(dio: _dioWith(adapter));

    final bytes = await fetcher.tileBytes(14, 1, 2, apiKey: 'k');

    expect(bytes, utf8.encode(adapter.requestedPaths.single));
  });

  test('a cache hit for the same z/x/y does not refetch', () async {
    final adapter = _FixtureAdapter();
    final fetcher = PatinaTileFetcher(dio: _dioWith(adapter));

    await fetcher.tileBytes(14, 1, 2, apiKey: 'k');
    await fetcher.tileBytes(14, 1, 2, apiKey: 'k');

    expect(adapter.requestedPaths, hasLength(1));
  });

  test('distinct z/x/y each fetch independently', () async {
    final adapter = _FixtureAdapter();
    final fetcher = PatinaTileFetcher(dio: _dioWith(adapter));

    await fetcher.tileBytes(14, 1, 2, apiKey: 'k');
    await fetcher.tileBytes(14, 3, 4, apiKey: 'k');

    expect(adapter.requestedPaths, hasLength(2));
  });

  test(
    'LRU eviction drops the oldest tile once maxTiles is exceeded',
    () async {
      final adapter = _FixtureAdapter();
      final fetcher = PatinaTileFetcher(dio: _dioWith(adapter), maxTiles: 2);

      await fetcher.tileBytes(14, 1, 1, apiKey: 'k'); // A
      await fetcher.tileBytes(14, 2, 2, apiKey: 'k'); // B
      await fetcher.tileBytes(14, 3, 3, apiKey: 'k'); // C — evicts A (oldest)
      expect(adapter.requestedPaths, hasLength(3));

      // B and C should both still be cached (no refetch).
      await fetcher.tileBytes(14, 2, 2, apiKey: 'k');
      await fetcher.tileBytes(14, 3, 3, apiKey: 'k');
      expect(adapter.requestedPaths, hasLength(3));

      // A was evicted, so this must refetch.
      await fetcher.tileBytes(14, 1, 1, apiKey: 'k');
      expect(adapter.requestedPaths, hasLength(4));
    },
  );

  test('a fetch hit refreshes recency, protecting it from eviction', () async {
    final adapter = _FixtureAdapter();
    final fetcher = PatinaTileFetcher(dio: _dioWith(adapter), maxTiles: 2);

    await fetcher.tileBytes(14, 1, 1, apiKey: 'k'); // A
    await fetcher.tileBytes(14, 2, 2, apiKey: 'k'); // B — order [A, B]
    await fetcher.tileBytes(14, 1, 1, apiKey: 'k'); // hit A — order [B, A]
    expect(adapter.requestedPaths, hasLength(2));

    await fetcher.tileBytes(14, 3, 3, apiKey: 'k'); // C — evicts B, not A
    expect(adapter.requestedPaths, hasLength(3));

    // A survived the eviction.
    await fetcher.tileBytes(14, 1, 1, apiKey: 'k');
    expect(adapter.requestedPaths, hasLength(3));

    // B was evicted.
    await fetcher.tileBytes(14, 2, 2, apiKey: 'k');
    expect(adapter.requestedPaths, hasLength(4));
  });
}
