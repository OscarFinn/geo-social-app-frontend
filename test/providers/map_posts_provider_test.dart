import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/models/filter_state.dart';
import 'package:geo_social/models/map_post.dart';
import 'package:geo_social/providers/map_posts_provider.dart';

class FakeMapPostsApi implements MapPostsApi {
  FakeMapPostsApi({required this.result});
  final List<MapPost> result;

  @override
  Future<List<MapPost>> getMapPosts({
    required List<String> cells,
    required int resolution,
    required double lat,
    required double lng,
    required FilterState filter,
  }) async =>
      result;
}

MapPost _mapPost(String cellId) => MapPost(
      cellId: cellId,
      resolution: 12,
      postCount: 3,
      topPostId: 'post-$cellId',
      topPostImage: null,
    );

const _key = (
  cells: ['cell1', 'cell2'],
  resolution: 12,
  lat: 51.5,
  lng: -0.1,
  filter: FilterState(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('mapPostsProvider', () {
    group('given a successful load with posts', () {
      test('when built, then state contains the returned map posts', () async {
        final posts = [_mapPost('cell1'), _mapPost('cell2')];

        final container = ProviderContainer(overrides: [
          mapPostsApiProvider.overrideWithValue(FakeMapPostsApi(result: posts)),
        ]);
        addTearDown(container.dispose);

        await container.read(mapPostsProvider(_key).future);

        final state = container.read(mapPostsProvider(_key)).value!;
        expect(state.map((p) => p.cellId), ['cell1', 'cell2']);
      });
    });

    group('given an empty viewport', () {
      test('when built with no cells, then state is an empty list', () async {
        const emptyKey = (cells: <String>[], resolution: 12, lat: 51.5, lng: -0.1, filter: FilterState());

        final container = ProviderContainer(overrides: [
          mapPostsApiProvider.overrideWithValue(FakeMapPostsApi(result: [])),
        ]);
        addTearDown(container.dispose);

        await container.read(mapPostsProvider(emptyKey).future);

        expect(container.read(mapPostsProvider(emptyKey)).value!, isEmpty);
      });
    });
  });
}
