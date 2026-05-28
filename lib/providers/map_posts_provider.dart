import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/posts_api.dart' as posts_api;
import '../models/filter_state.dart';
import '../models/map_post.dart';

typedef MapPostsKey = ({
  List<String> cells,
  int resolution,
  double lat,
  double lng,
  FilterState filter,
});

abstract class MapPostsApi {
  Future<List<MapPost>> getMapPosts({
    required List<String> cells,
    required int resolution,
    required double lat,
    required double lng,
    required FilterState filter,
  });
}

class _RealMapPostsApi implements MapPostsApi {
  @override
  Future<List<MapPost>> getMapPosts({
    required List<String> cells,
    required int resolution,
    required double lat,
    required double lng,
    required FilterState filter,
  }) =>
      posts_api.getMapPosts(
        cells: cells,
        resolution: resolution,
        lat: lat,
        lng: lng,
        sort: filter.sort,
        from: filter.from,
        months: filter.months,
      );
}

final mapPostsApiProvider =
    Provider<MapPostsApi>((ref) => _RealMapPostsApi());

class MapPostsNotifier extends AsyncNotifier<List<MapPost>> {
  MapPostsNotifier(this._key);
  final MapPostsKey _key;

  @override
  Future<List<MapPost>> build() => ref.read(mapPostsApiProvider).getMapPosts(
        cells: _key.cells,
        resolution: _key.resolution,
        lat: _key.lat,
        lng: _key.lng,
        filter: _key.filter,
      );
}

final mapPostsProvider =
    AsyncNotifierProvider.family<MapPostsNotifier, List<MapPost>, MapPostsKey>(
  (key) => MapPostsNotifier(key),
);
