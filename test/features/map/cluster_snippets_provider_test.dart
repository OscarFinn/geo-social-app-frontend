import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/cluster_snippets_provider.dart';
import 'package:geo_social/features/map/last_known_position_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';

import '../../support/fixtures.dart';

// ── Helpers ───────────────────────────────────────────────────────────────────

class _FakeClusterSnippetsApi implements ClusterSnippetsApi {
  _FakeClusterSnippetsApi(this.posts);
  final List<Post> posts;
  final List<List<String>> calls = [];

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async {
    calls.add(ids);
    final byId = {for (final p in posts) p.id: p};
    return (
      [
        for (final id in ids)
          if (byId.containsKey(id)) byId[id]!,
      ],
      <String, PostStats>{},
    );
  }
}

/// A fake whose [getPostsByIds] resolution is caller-controlled per call,
/// so a test can suspend one batch mid-loop and observe state before it
/// resolves — the shape needed to reproduce an abandoned-build race.
class _ManualClusterSnippetsApi implements ClusterSnippetsApi {
  final List<List<String>> calls = [];
  final List<Completer<(List<Post>, Map<String, PostStats>)>> _completers = [];

  Completer<(List<Post>, Map<String, PostStats>)> completerForCall(int index) =>
      _completers[index];

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) {
    calls.add(ids);
    final completer = Completer<(List<Post>, Map<String, PostStats>)>();
    _completers.add(completer);
    return completer.future;
  }
}

MarkerCluster _cluster(String seedId) => MarkerCluster(
  seed: NearPoint(
    id: seedId,
    lat: 51.5,
    lng: -0.1,
    score: 0,
    publishedAt: DateTime(2026, 1, 1),
    visibility: Visibility.public,
    isFriend: false,
    isOwn: false,
    postType: PostType.textOnly,
  ),
  count: 1,
  radiusMetres: 50,
  spread: 0,
  memberIds: [seedId],
  hull: const [],
  centroid: const (lat: 51.5, lng: -0.1),
);

// Extends the real notifier type so overrideWith type-checks, but skips its
// viewport/budget machinery — tests drive the selected set directly, since
// clusterSnippetsProvider only ever reads previewSelectionProvider.selected.
class _FakePreviewSelection extends PreviewSelectionNotifier {
  @override
  PreviewSlotAssignment build() => (selected: const [], slots: const {});
  void set(List<MarkerCluster> clusters) =>
      state = (selected: clusters, slots: const {});
}

({ProviderContainer container, _FakePreviewSelection selection}) _container({
  required List<MarkerCluster> clusters,
  required ClusterSnippetsApi api,
  double? lat = 51.5,
  double? lng = -0.1,
}) {
  final fakeSelection = _FakePreviewSelection();
  final container = ProviderContainer(
    overrides: [
      clusterSnippetsApiProvider.overrideWithValue(api),
      lastKnownPositionProvider.overrideWithValue(
        lat == null || lng == null ? null : (lat: lat, lng: lng),
      ),
      previewSelectionProvider.overrideWith(() => fakeSelection),
    ],
  );
  container.listen(previewSelectionProvider, (_, _) {}, fireImmediately: true);
  fakeSelection.set(clusters);
  return (container: container, selection: fakeSelection);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('clusterSnippetsProvider', () {
    test('fetches seed ids from current clusters', () async {
      final c1 = _cluster('s1');
      final c2 = _cluster('s2');
      final api = _FakeClusterSnippetsApi([
        buildPost(id: 's1'),
        buildPost(id: 's2'),
      ]);
      final (:container, :selection) = _container(clusters: [c1, c2], api: api);
      addTearDown(container.dispose);

      final result = await container.read(clusterSnippetsProvider.future);

      expect(result.keys, containsAll(['s1', 's2']));
    });

    test('returns Post objects keyed by seed id', () async {
      final post = buildPost(id: 'seed1', body: 'hello world');
      final api = _FakeClusterSnippetsApi([post]);
      final (:container, :selection) = _container(
        clusters: [_cluster('seed1')],
        api: api,
      );
      addTearDown(container.dispose);

      final result = await container.read(clusterSnippetsProvider.future);

      expect(result['seed1']?.body, 'hello world');
    });

    test(
      'does not re-fetch already cached seeds when the selection recomputes',
      () async {
        final api = _FakeClusterSnippetsApi([buildPost(id: 's1')]);
        final (:container, :selection) = _container(
          clusters: [_cluster('s1')],
          api: api,
        );
        addTearDown(container.dispose);

        // First fetch
        await container.read(clusterSnippetsProvider.future);
        expect(api.calls, hasLength(1));

        // Simulate a recluster (e.g. a tilt change) that yields the same seeds.
        selection.set([_cluster('s1')]);
        await container.read(clusterSnippetsProvider.future);

        // No second API call because s1 is already cached
        expect(api.calls, hasLength(1));
      },
    );

    test('delta-fetches only unseen ids when new seeds appear', () async {
      final api = _FakeClusterSnippetsApi([
        buildPost(id: 's1'),
        buildPost(id: 's2'),
      ]);
      final (:container, :selection) = _container(
        clusters: [_cluster('s1')],
        api: api,
      );
      addTearDown(container.dispose);

      // First fetch: only s1
      await container.read(clusterSnippetsProvider.future);
      expect(api.calls.last, ['s1']);

      // Update clusters to include s2
      selection.set([_cluster('s1'), _cluster('s2')]);
      await container.read(clusterSnippetsProvider.future);

      // Only s2 should be fetched; s1 is cached
      expect(api.calls.last, ['s2']);
    });

    test('skips fetch when no position is available', () async {
      final api = _FakeClusterSnippetsApi([buildPost(id: 's1')]);
      final (:container, :selection) = _container(
        clusters: [_cluster('s1')],
        api: api,
        lat: null,
        lng: null,
      );
      addTearDown(container.dispose);

      await container.read(clusterSnippetsProvider.future);

      expect(api.calls, isEmpty);
    });

    test('chunks requests when missing ids exceed 50', () async {
      final seedIds = List.generate(60, (i) => 's$i');
      final posts = seedIds.map((id) => buildPost(id: id)).toList();
      final api = _FakeClusterSnippetsApi(posts);
      final clusters = seedIds.map(_cluster).toList();
      final (:container, :selection) = _container(clusters: clusters, api: api);
      addTearDown(container.dispose);

      await container.read(clusterSnippetsProvider.future);

      expect(api.calls, hasLength(2));
      expect(api.calls[0], hasLength(50));
      expect(api.calls[1], hasLength(10));
    });

    test(
      'publishes state after each batch, not only once the whole build finishes',
      () async {
        final seedIds = List.generate(60, (i) => 's$i');
        final posts = {for (final id in seedIds) id: buildPost(id: id)};
        final api = _ManualClusterSnippetsApi();
        final clusters = seedIds.map(_cluster).toList();
        final (:container, :selection) = _container(
          clusters: clusters,
          api: api,
        );
        addTearDown(container.dispose);

        container.read(clusterSnippetsProvider);

        // Resolve the first batch (50 ids) only; the second batch's request is
        // in flight but its response never lands yet.
        api.completerForCall(0).complete((
          [for (final id in seedIds.take(50)) posts[id]!],
          <String, PostStats>{},
        ));
        await Future<void>.delayed(Duration.zero);

        final midLoop = container.read(clusterSnippetsProvider);
        expect(midLoop.value?.keys, containsAll(seedIds.take(50)));
        expect(midLoop.value?.keys, isNot(contains('s50')));

        // Not asserted via `.future` here: it settles on the first `state=`
        // write, not once build() itself returns, so a second read of the
        // notifier's current AsyncValue is what reflects the eventual result.
        api.completerForCall(1).complete((
          [for (final id in seedIds.skip(50)) posts[id]!],
          <String, PostStats>{},
        ));
        await Future<void>.delayed(Duration.zero);

        expect(
          container.read(clusterSnippetsProvider).value?.keys,
          containsAll(seedIds),
        );
      },
    );

    test('a batch already committed to the result survives a build the next '
        'selection change abandons mid-loop', () async {
      final seedIds = List.generate(60, (i) => 's$i');
      final posts = {for (final id in seedIds) id: buildPost(id: id)};
      final api = _ManualClusterSnippetsApi();
      final clusters = seedIds.map(_cluster).toList();
      final (:container, :selection) = _container(clusters: clusters, api: api);
      addTearDown(container.dispose);

      // Kicks off the first build; its future is intentionally never
      // awaited — it is the one this test abandons mid-loop.
      container.read(clusterSnippetsProvider.future);

      // First batch (50 ids) lands and commits before anything supersedes it.
      api.completerForCall(0).complete((
        [for (final id in seedIds.take(50)) posts[id]!],
        <String, PostStats>{},
      ));
      await Future<void>.delayed(Duration.zero);

      // Selection recomputes to a smaller set before the second batch (the
      // remaining 10 ids) resolves — that request is abandoned mid-flight.
      final sNew = buildPost(id: 's_new');
      final newSelection = [
        ...seedIds.take(10).map(_cluster),
        _cluster('s_new'),
      ];
      selection.set(newSelection);
      final future2 = container.read(clusterSnippetsProvider.future);

      // Only the genuinely-unfetched id is requested; the third call is the
      // new build's, not a re-request of ids the abandoned build already had.
      expect(api.calls, hasLength(3));
      expect(api.calls[2], ['s_new']);
      api.completerForCall(2).complete(([sNew], <String, PostStats>{}));

      final result2 = await future2;

      // The abandoned build's already-committed batch must not be lost.
      expect(result2['s0']?.id, 's0');
      expect(result2['s9']?.id, 's9');
      expect(result2['s_new']?.id, 's_new');
    });
  });
}
