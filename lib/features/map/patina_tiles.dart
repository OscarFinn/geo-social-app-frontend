/// MapTiler MVT fetch for the vector patina pipeline, bounded by an LRU byte
/// cache — lifted from `patina_repaint_spike.dart`'s proven fetch/gzip
/// handling, productionised with an injectable [Dio] and cache bound.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Default cache bound: comfortably covers one settled viewport's tile
/// enumeration plus its immediate neighbours across a few settles, without
/// holding the whole session's tiles in memory.
const kDefaultMaxPatinaTiles = 64;

/// Fetches one MapTiler v3 vector tile's raw MVT bytes, gzip-decoded if
/// needed, behind an LRU cache keyed `'z/x/y'` so repeated settles over the
/// same tiles never refetch. [maxTiles] bounds the cache; the least
/// recently used tile is evicted once a fetch would exceed it, and a cache
/// hit refreshes that tile's recency.
class PatinaTileFetcher {
  PatinaTileFetcher({Dio? dio, this.maxTiles = kDefaultMaxPatinaTiles})
    : _dio = dio ?? Dio();

  final Dio _dio;
  final int maxTiles;

  /// Insertion order doubles as recency order: every hit or fresh insert
  /// removes-then-reinserts its entry, so the map's first key is always
  /// least-recently-used (mirrors `ClustersNotifier._memo`'s own LRU).
  final _cache = <String, Uint8List>{};

  /// Returns tile `(z, x, y)`'s raw MVT bytes, fetching and caching it if
  /// not already held.
  Future<Uint8List> tileBytes(
    int z,
    int x,
    int y, {
    required String apiKey,
  }) async {
    final key = '$z/$x/$y';
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached; // reinsert refreshes LRU recency on hit too
      return cached;
    }

    final url = 'https://api.maptiler.com/tiles/v3/$z/$x/$y.pbf?key=$apiKey';
    final response = await _dio.get<List<int>>(
      url,
      options: Options(responseType: ResponseType.bytes),
    );
    final raw = Uint8List.fromList(response.data!);
    // MapTiler serves MVTs gzip-compressed; the bytes responseType bypasses
    // Dio's own content-decoding, so sniff the gzip magic bytes rather than
    // trust a header an intermediate proxy could have stripped.
    final bytes = raw.length >= 2 && raw[0] == 0x1f && raw[1] == 0x8b
        ? Uint8List.fromList(GZipCodec().decode(raw))
        : raw;

    _cache[key] = bytes;
    if (_cache.length > maxTiles) {
      _cache.remove(_cache.keys.first);
    }
    return bytes;
  }
}

/// The single [PatinaTileFetcher] (and so its LRU tile cache) shared across
/// every shard build for the lifetime of the container.
final patinaTileFetcherProvider = Provider<PatinaTileFetcher>(
  (ref) => PatinaTileFetcher(),
  name: 'patinaTileFetcher',
);
