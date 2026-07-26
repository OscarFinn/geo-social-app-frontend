import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/observability/memory_probe_provider.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/features/map/cluster_snippets_provider.dart';
import 'package:geo_social/features/map/cluster_thumbnail_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';

import '../../support/fixtures.dart';

class _FakePreviewSelection extends PreviewSelectionNotifier {
  @override
  PreviewSlotAssignment build() => (selected: const [], slots: const {});
  void set(PreviewSlotAssignment v) => state = v;
}

class _FakeClusterSnippets extends ClusterSnippetsNotifier {
  _FakeClusterSnippets(this._posts);
  final Map<String, Post> _posts;
  @override
  Future<Map<String, Post>> build() async => _posts;
}

class _FakeThumbnailApi implements ClusterThumbnailApi {
  final Map<String, Uint8List> bytesByKey = {};
  final Set<String> failKeys = {};
  final List<(String key, MediaVariant variant)> calls = [];

  @override
  Future<Uint8List> fetchBytes(SignedMedia media, MediaVariant variant) async {
    calls.add((media.key, variant));
    if (failKeys.contains(media.key)) throw Exception('fetch failed');
    return bytesByKey[media.key] ?? Uint8List(0);
  }
}

MarkerCluster _cluster(String seedId) => MarkerCluster(
  seed: NearPoint(
    id: seedId,
    lat: 0,
    lng: 0,
    score: 0,
    publishedAt: DateTime.utc(2026, 1, 1),
    visibility: Visibility.public,
    isFriend: false,
    isOwn: false,
    postType: PostType.camera,
  ),
  count: 1,
  radiusMetres: 100,
  spread: 0,
  memberIds: [seedId],
  hull: const [],
  centroid: (lat: 0, lng: 0),
);

PreviewSlotAssignment _selectionOf(List<String> seedIds) => (
  selected: [for (final id in seedIds) _cluster(id)],
  slots: {for (var i = 0; i < seedIds.length; i++) seedIds[i]: i},
);

({
  ProviderContainer container,
  _FakePreviewSelection selection,
  _FakeThumbnailApi api,
})
_setup({
  required Map<String, Post> posts,
  _FakeThumbnailApi? api,
  ClusterThumbnailNotifier Function()? notifier,
}) {
  final fakeSelection = _FakePreviewSelection();
  final fakeApi = api ?? _FakeThumbnailApi();
  final container = ProviderContainer(
    overrides: [
      previewSelectionProvider.overrideWith(() => fakeSelection),
      clusterSnippetsProvider.overrideWith(() => _FakeClusterSnippets(posts)),
      clusterThumbnailApiProvider.overrideWithValue(fakeApi),
      if (notifier != null) clusterThumbnailProvider.overrideWith(notifier),
    ],
  );
  addTearDown(container.dispose);
  container.listen(clusterThumbnailProvider, (_, _) {}, fireImmediately: true);
  return (container: container, selection: fakeSelection, api: fakeApi);
}

void main() {
  test('only selected ids are fetched', () async {
    final posts = {
      'a': buildPost(
        id: 'a',
        image: const SignedMedia(key: 'posts/a.webp', token: 't'),
      ),
      'b': buildPost(
        id: 'b',
        image: const SignedMedia(key: 'posts/b.webp', token: 't'),
      ),
    };
    final (:container, :selection, :api) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf(['a']));
    await container.read(clusterThumbnailProvider.notifier).whenIdle();

    expect(api.calls.map((c) => c.$1), ['posts/a.webp']);
  });

  test('cached keys are not refetched on an unchanged reselection', () async {
    final posts = {
      'a': buildPost(
        id: 'a',
        image: const SignedMedia(key: 'posts/a.webp', token: 't'),
      ),
    };
    final (:container, :selection, :api) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf(['a']));
    await container.read(clusterThumbnailProvider.notifier).whenIdle();
    expect(api.calls, hasLength(1));

    // Same seed reselected (e.g. an unrelated recluster) — must not refetch.
    selection.set(_selectionOf(['a']));
    await container.read(clusterThumbnailProvider.notifier).whenIdle();
    expect(api.calls, hasLength(1));
  });

  test('a selection delta fetches only the newly added keys', () async {
    final posts = {
      'a': buildPost(
        id: 'a',
        image: const SignedMedia(key: 'posts/a.webp', token: 't'),
      ),
      'b': buildPost(
        id: 'b',
        image: const SignedMedia(key: 'posts/b.webp', token: 't'),
      ),
    };
    final (:container, :selection, :api) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf(['a']));
    await container.read(clusterThumbnailProvider.notifier).whenIdle();
    expect(api.calls, hasLength(1));

    selection.set(_selectionOf(['a', 'b']));
    await container.read(clusterThumbnailProvider.notifier).whenIdle();

    expect(api.calls, hasLength(2));
    expect(api.calls.last.$1, 'posts/b.webp');
  });

  test(
    'a failed fetch leaves that marker in loading state with no same-frame retry',
    () async {
      final posts = {
        'a': buildPost(
          id: 'a',
          image: const SignedMedia(key: 'posts/a.webp', token: 't'),
        ),
      };
      final fakeApi = _FakeThumbnailApi()..failKeys.add('posts/a.webp');
      final (:container, :selection, :api) = _setup(posts: posts, api: fakeApi);
      await container.read(clusterSnippetsProvider.future);

      selection.set(_selectionOf(['a']));
      await container.read(clusterThumbnailProvider.notifier).whenIdle();

      expect(
        container.read(clusterThumbnailProvider),
        isNot(contains('posts/a.webp')),
      );
      expect(api.calls, hasLength(1));

      // Reactive rebuild with the same (still-failed) selection — no retry.
      selection.set(_selectionOf(['a']));
      await container.read(clusterThumbnailProvider.notifier).whenIdle();

      expect(api.calls, hasLength(1));
      expect(
        container.read(clusterThumbnailProvider),
        isNot(contains('posts/a.webp')),
      );
    },
  );

  test('a failed key is retried once retryAfter has elapsed', () async {
    final posts = {
      'a': buildPost(
        id: 'a',
        image: const SignedMedia(key: 'posts/a.webp', token: 't'),
      ),
    };
    var now = DateTime.utc(2026, 7, 22, 12);
    final fakeApi = _FakeThumbnailApi()..failKeys.add('posts/a.webp');
    final (:container, :selection, :api) = _setup(
      posts: posts,
      api: fakeApi,
      notifier: () => ClusterThumbnailNotifier(
        retryAfter: const Duration(seconds: 10),
        clock: () => now,
      ),
    );
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf(['a']));
    await container.read(clusterThumbnailProvider.notifier).whenIdle();
    expect(api.calls, hasLength(1));

    // Inside the retry window — still no refetch.
    now = now.add(const Duration(seconds: 5));
    selection.set(_selectionOf(['a']));
    await container.read(clusterThumbnailProvider.notifier).whenIdle();
    expect(api.calls, hasLength(1));

    // Past the window — the same key is attempted again, and a success now
    // caches it.
    now = now.add(const Duration(seconds: 6));
    api.failKeys.clear();
    api.bytesByKey['posts/a.webp'] = Uint8List.fromList([7]);
    selection.set(_selectionOf(['a']));
    await container.read(clusterThumbnailProvider.notifier).whenIdle();
    expect(api.calls, hasLength(2));
    expect(container.read(clusterThumbnailProvider), contains('posts/a.webp'));
  });

  test('fetches both the post image and the avatar for a seed', () async {
    final posts = {
      'a': buildPost(
        id: 'a',
        image: const SignedMedia(key: 'posts/a.webp', token: 't'),
        avatar: const SignedMedia(key: 'avatars/a.webp', token: 't'),
      ),
    };
    final (:container, :selection, :api) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf(['a']));
    await container.read(clusterThumbnailProvider.notifier).whenIdle();

    expect(
      api.calls,
      unorderedEquals([
        ('posts/a.webp', MediaVariant.postThumb),
        ('avatars/a.webp', MediaVariant.avatarThumb),
      ]),
    );
  });

  group('settle profiling', () {
    test('counts a fetch attempt in settleProfiler when enabled', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      final posts = {
        'a': buildPost(
          id: 'a',
          image: const SignedMedia(key: 'posts/a.webp', token: 't'),
        ),
      };
      final (:container, :selection, :api) = _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);

      selection.set(_selectionOf(['a']));
      await container.read(clusterThumbnailProvider.notifier).whenIdle();

      expect(settleProfiler.records.single.thumbnailFetches, 1);
    });

    test('records nothing when disabled', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: false);
      addTearDown(() => settleProfiler = original);

      final posts = {
        'a': buildPost(
          id: 'a',
          image: const SignedMedia(key: 'posts/a.webp', token: 't'),
        ),
      };
      final (:container, :selection, :api) = _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);

      selection.set(_selectionOf(['a']));
      await container.read(clusterThumbnailProvider.notifier).whenIdle();

      expect(settleProfiler.records, isEmpty);
    });

    test(
      'registers a gauge on memoryProbeProvider reporting total cache bytes',
      () async {
        final original = settleProfiler;
        settleProfiler = SettleProfiler(enabled: true);
        addTearDown(() => settleProfiler = original);

        final posts = {
          'a': buildPost(
            id: 'a',
            image: const SignedMedia(key: 'posts/a.webp', token: 't'),
          ),
        };
        final fakeApi = _FakeThumbnailApi()
          ..bytesByKey['posts/a.webp'] = Uint8List(1000);
        final (:container, :selection, :api) = _setup(
          posts: posts,
          api: fakeApi,
        );
        await container.read(clusterSnippetsProvider.future);

        selection.set(_selectionOf(['a']));
        await container.read(clusterThumbnailProvider.notifier).whenIdle();

        final gauges = container.read(memoryProbeProvider).snapshot().gauges;
        expect(gauges['clusterThumbnailCacheBytes'], 1000);
      },
    );
  });
}
