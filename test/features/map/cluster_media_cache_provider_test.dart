import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/observability/memory_probe_provider.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/features/map/cluster_media_cache_provider.dart';
import 'package:geo_social/features/map/cluster_snippets_provider.dart';
import 'package:geo_social/features/map/cluster_thumbnail_provider.dart';
import 'package:geo_social/features/map/location_last_known_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';

import '../../support/fixtures.dart';

// ── Shared fixtures ──────────────────────────────────────────────────────────

MarkerCluster _cluster(String seedId, {PostType postType = PostType.camera}) =>
    MarkerCluster(
      seed: NearPoint(
        id: seedId,
        lat: 51.5,
        lng: -0.1,
        score: 0,
        publishedAt: DateTime.utc(2026, 1, 1),
        visibility: Visibility.public,
        isFriend: false,
        isOwn: false,
        postType: postType,
      ),
      count: 1,
      radiusMetres: 100,
      spread: 0,
      memberIds: [seedId],
      hull: const [],
      centroid: const (lat: 51.5, lng: -0.1),
    );

List<MarkerCluster> _selectionOf(List<String> ids) => [
  for (final id in ids)
    _cluster(
      id,
      postType: id.startsWith('text') ? PostType.textOnly : PostType.camera,
    ),
];

/// A camera post whose image key is `'$id-img'`.
Post _photoPost(String id) => buildPost(
  id: id,
  postType: PostType.camera,
  image: SignedMedia(key: '$id-img', token: 't'),
);

NearPointColumns _near(List<String> ids) => NearPointColumns(
  ids: ids,
  lats: Float64List(ids.length),
  lngs: Float64List(ids.length),
  scores: Int32List(ids.length),
  publishedAtTimestamps: Int64List(ids.length),
  flags: Uint8List(ids.length),
);

Future<Uint8List> _solidPng(int size, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(size, size);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// Fires exactly one frame so a scheduled flush runs, without a widget tree.
void _pumpFrame() {
  SchedulerBinding.instance
    ..handleBeginFrame(Duration.zero)
    ..handleDrawFrame();
}

/// Real (non-fake) wait for the notifier's next composition to reach a
/// flush — polls for a registered frame callback rather than private state,
/// since composing does genuine async engine work a plain `test()` binding
/// can't fast-forward.
Future<void> _awaitScheduledFlush() async {
  while (SchedulerBinding.instance.transientCallbackCount == 0) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _FakePreviewSelection extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
  void set(List<MarkerCluster> v) => state = v;
}

class _FakeMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();
  void setNear(NearPointColumns near) => state = state.copyWith(near: near);
}

/// Answers every request with whatever [posts] carries under the requested
/// ids, recording each call's id list.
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

/// A fake whose [getPostsByIds] resolution is caller-controlled per call, so
/// a test can suspend one batch mid-round and observe state before it
/// resolves.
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

/// Skips both network fetches — snippets and thumbnails are seeded directly
/// via [ClusterMediaCacheNotifier.debugSeedSnippets]/[debugSeedThumbnails] —
/// while keeping [ClusterMediaCacheNotifier.composeImages]'s real
/// retention/eviction/decode behaviour. For tests that only care about the
/// compose stage.
class _FakeComposeOnly extends ClusterMediaCacheNotifier {
  _FakeComposeOnly({super.previewImageCacheCap});

  @override
  void fetchSnippets() {}
  @override
  void fetchThumbnails() {}
}

/// Skips the snippets network fetch only — seeded directly via
/// [ClusterMediaCacheNotifier.debugSeedSnippets] — while keeping
/// [ClusterMediaCacheNotifier.fetchThumbnails]/[composeImages]'s real
/// behaviour. For tests exercising the thumbnail-fetch stage without also
/// timing a snippets fetch.
class _FakeThumbnailStage extends ClusterMediaCacheNotifier {
  _FakeThumbnailStage({super.thumbnailRetryAfter, super.clock});

  @override
  void fetchSnippets() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ── Snippets stage ─────────────────────────────────────────────────────

  group('snippets stage', () {
    ({ProviderContainer container, _FakePreviewSelection selection}) setup({
      required List<MarkerCluster> clusters,
      required ClusterSnippetsApi api,
      double? lat = 51.5,
      double? lng = -0.1,
    }) {
      final fakeSelection = _FakePreviewSelection();
      final container = ProviderContainer(
        overrides: [
          clusterSnippetsApiProvider.overrideWithValue(api),
          locationLastKnownProvider.overrideWithValue(
            lat == null || lng == null ? null : (lat: lat, lng: lng),
          ),
          clusterPreviewSelectionProvider.overrideWith(() => fakeSelection),
          // The merged notifier always watches mapDataProvider for the
          // image-compose stage's eviction check -- fake it so the real
          // notifier's GPS/location plugin calls never run here.
          mapDataProvider.overrideWith(() => _FakeMapNotifier()),
        ],
      );
      addTearDown(container.dispose);
      container.listen(
        clusterMediaCacheProvider,
        (_, _) {},
        fireImmediately: true,
      );
      fakeSelection.set(clusters);
      return (container: container, selection: fakeSelection);
    }

    test('fetches seed ids from current clusters', () async {
      final c1 = _cluster('s1');
      final c2 = _cluster('s2');
      final api = _FakeClusterSnippetsApi([
        buildPost(id: 's1'),
        buildPost(id: 's2'),
      ]);
      final (:container, selection: _) = setup(clusters: [c1, c2], api: api);
      addTearDown(container.dispose);

      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleSnippets();

      expect(
        container.read(clusterMediaCacheProvider).snippets.keys,
        containsAll(['s1', 's2']),
      );
    });

    test('returns Post objects keyed by seed id', () async {
      final post = buildPost(id: 'seed1', body: 'hello world');
      final api = _FakeClusterSnippetsApi([post]);
      final (:container, selection: _) = setup(
        clusters: [_cluster('seed1')],
        api: api,
      );

      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleSnippets();

      expect(
        container.read(clusterMediaCacheProvider).snippets['seed1']?.body,
        'hello world',
      );
    });

    test(
      'does not re-fetch already cached seeds when the selection recomputes',
      () async {
        final api = _FakeClusterSnippetsApi([buildPost(id: 's1')]);
        final (:container, :selection) = setup(
          clusters: [_cluster('s1')],
          api: api,
        );

        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleSnippets();
        expect(api.calls, hasLength(1));

        // Simulate a recluster (e.g. a tilt change) that yields the same seeds.
        selection.set([_cluster('s1')]);
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleSnippets();

        expect(api.calls, hasLength(1));
      },
    );

    test('delta-fetches only unseen ids when new seeds appear', () async {
      final api = _FakeClusterSnippetsApi([
        buildPost(id: 's1'),
        buildPost(id: 's2'),
      ]);
      final (:container, :selection) = setup(
        clusters: [_cluster('s1')],
        api: api,
      );

      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleSnippets();
      expect(api.calls.last, ['s1']);

      selection.set([_cluster('s1'), _cluster('s2')]);
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleSnippets();

      expect(api.calls.last, ['s2']);
    });

    test('skips fetch when no position is available', () async {
      final api = _FakeClusterSnippetsApi([buildPost(id: 's1')]);
      final (:container, selection: _) = setup(
        clusters: [_cluster('s1')],
        api: api,
        lat: null,
        lng: null,
      );

      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleSnippets();

      expect(api.calls, isEmpty);
    });

    test('chunks requests when missing ids exceed 50', () async {
      final seedIds = List.generate(60, (i) => 's$i');
      final posts = seedIds.map((id) => buildPost(id: id)).toList();
      final api = _FakeClusterSnippetsApi(posts);
      final clusters = seedIds.map(_cluster).toList();
      final (:container, selection: _) = setup(clusters: clusters, api: api);

      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleSnippets();

      expect(api.calls, hasLength(2));
      expect(api.calls[0], hasLength(50));
      expect(api.calls[1], hasLength(10));
    });

    test(
      'publishes state after each batch, not only once the whole round finishes',
      () async {
        final seedIds = List.generate(60, (i) => 's$i');
        final posts = {for (final id in seedIds) id: buildPost(id: id)};
        final api = _ManualClusterSnippetsApi();
        final clusters = seedIds.map(_cluster).toList();
        final (:container, selection: _) = setup(clusters: clusters, api: api);

        container.read(clusterMediaCacheProvider);

        // Resolve the first batch (50 ids) only; the second batch's request is
        // in flight but its response never lands yet.
        api.completerForCall(0).complete((
          [for (final id in seedIds.take(50)) posts[id]!],
          <String, PostStats>{},
        ));
        await Future<void>.delayed(Duration.zero);

        final midRound = container.read(clusterMediaCacheProvider);
        expect(midRound.snippets.keys, containsAll(seedIds.take(50)));
        expect(midRound.snippets.keys, isNot(contains('s50')));

        api.completerForCall(1).complete((
          [for (final id in seedIds.skip(50)) posts[id]!],
          <String, PostStats>{},
        ));
        await Future<void>.delayed(Duration.zero);

        expect(
          container.read(clusterMediaCacheProvider).snippets.keys,
          containsAll(seedIds),
        );
      },
    );

    test('a batch already committed to the result survives a round the next '
        'selection change abandons mid-loop', () async {
      final seedIds = List.generate(60, (i) => 's$i');
      final posts = {for (final id in seedIds) id: buildPost(id: id)};
      final api = _ManualClusterSnippetsApi();
      final clusters = seedIds.map(_cluster).toList();
      final (:container, :selection) = setup(clusters: clusters, api: api);

      // Kicks off the first fetch round.
      container.read(clusterMediaCacheProvider);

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
      // Forces the new build synchronously -- a plain container.listen
      // callback is scheduled rather than run inline, but a read always
      // recomputes an outdated provider immediately.
      container.read(clusterMediaCacheProvider);

      // Only the genuinely-unfetched id is requested; the third call is the
      // new round's, not a re-request of ids the abandoned round already had.
      expect(api.calls, hasLength(3));
      expect(api.calls[2], ['s_new']);
      api.completerForCall(2).complete(([sNew], <String, PostStats>{}));

      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleSnippets();
      final result2 = container.read(clusterMediaCacheProvider).snippets;

      // The abandoned round's already-committed batch must not be lost.
      expect(result2['s0']?.id, 's0');
      expect(result2['s9']?.id, 's9');
      expect(result2['s_new']?.id, 's_new');
    });
  });

  // ── Thumbnails stage ────────────────────────────────────────────────────

  group('thumbnails stage', () {
    ({
      ProviderContainer container,
      _FakePreviewSelection selection,
      _FakeThumbnailApi api,
    })
    setup({
      required Map<String, Post> posts,
      _FakeThumbnailApi? api,
      ClusterMediaCacheNotifier Function()? notifier,
    }) {
      final fakeSelection = _FakePreviewSelection();
      final fakeApi = api ?? _FakeThumbnailApi();
      final container = ProviderContainer(
        overrides: [
          clusterPreviewSelectionProvider.overrideWith(() => fakeSelection),
          clusterThumbnailApiProvider.overrideWithValue(fakeApi),
          mapDataProvider.overrideWith(() => _FakeMapNotifier()),
          clusterMediaCacheProvider.overrideWith(
            notifier ?? () => _FakeThumbnailStage(),
          ),
        ],
      );
      addTearDown(container.dispose);
      container
          .read(clusterMediaCacheProvider.notifier)
          .debugSeedSnippets(posts);
      container.listen(
        clusterMediaCacheProvider,
        (_, _) {},
        fireImmediately: true,
      );
      return (container: container, selection: fakeSelection, api: fakeApi);
    }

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
      final (:container, :selection, :api) = setup(posts: posts);

      selection.set(_selectionOf(['a']));
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleThumbnails();

      expect(api.calls.map((c) => c.$1), ['posts/a.webp']);
    });

    test('cached keys are not refetched on an unchanged reselection', () async {
      final posts = {
        'a': buildPost(
          id: 'a',
          image: const SignedMedia(key: 'posts/a.webp', token: 't'),
        ),
      };
      final (:container, :selection, :api) = setup(posts: posts);

      selection.set(_selectionOf(['a']));
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleThumbnails();
      expect(api.calls, hasLength(1));

      selection.set(_selectionOf(['a']));
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleThumbnails();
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
      final (:container, :selection, :api) = setup(posts: posts);

      selection.set(_selectionOf(['a']));
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleThumbnails();
      expect(api.calls, hasLength(1));

      selection.set(_selectionOf(['a', 'b']));
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleThumbnails();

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
        final (:container, :selection, :api) = setup(
          posts: posts,
          api: fakeApi,
        );

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleThumbnails();

        expect(
          container.read(clusterMediaCacheProvider).thumbnails,
          isNot(contains('posts/a.webp')),
        );
        expect(api.calls, hasLength(1));

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleThumbnails();

        expect(api.calls, hasLength(1));
        expect(
          container.read(clusterMediaCacheProvider).thumbnails,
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
      final (:container, :selection, :api) = setup(
        posts: posts,
        api: fakeApi,
        notifier: () => _FakeThumbnailStage(
          thumbnailRetryAfter: const Duration(seconds: 10),
          clock: () => now,
        ),
      );

      selection.set(_selectionOf(['a']));
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleThumbnails();
      expect(api.calls, hasLength(1));

      // Inside the retry window — still no refetch.
      now = now.add(const Duration(seconds: 5));
      selection.set(_selectionOf(['a']));
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleThumbnails();
      expect(api.calls, hasLength(1));

      // Past the window — the same key is attempted again, and a success now
      // caches it.
      now = now.add(const Duration(seconds: 6));
      api.failKeys.clear();
      api.bytesByKey['posts/a.webp'] = Uint8List.fromList([7]);
      selection.set(_selectionOf(['a']));
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleThumbnails();
      expect(api.calls, hasLength(2));
      expect(
        container.read(clusterMediaCacheProvider).thumbnails,
        contains('posts/a.webp'),
      );
    });

    test('fetches both the post image and the avatar for a seed', () async {
      final posts = {
        'a': buildPost(
          id: 'a',
          image: const SignedMedia(key: 'posts/a.webp', token: 't'),
          avatar: const SignedMedia(key: 'avatars/a.webp', token: 't'),
        ),
      };
      final (:container, :selection, :api) = setup(posts: posts);

      selection.set(_selectionOf(['a']));
      await container
          .read(clusterMediaCacheProvider.notifier)
          .whenIdleThumbnails();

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
        final (:container, :selection, api: _) = setup(posts: posts);

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleThumbnails();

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
        final (:container, :selection, api: _) = setup(posts: posts);

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleThumbnails();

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
          final (:container, :selection, :api) = setup(
            posts: posts,
            api: fakeApi,
          );

          selection.set(_selectionOf(['a']));
          await container
              .read(clusterMediaCacheProvider.notifier)
              .whenIdleThumbnails();

          final gauges = container.read(memoryProbeProvider).snapshot().gauges;
          expect(gauges['clusterThumbnailCacheBytes'], 1000);
        },
      );
    });
  });

  // ── Preview images stage ────────────────────────────────────────────────

  group('preview images stage', () {
    ({
      ProviderContainer container,
      _FakePreviewSelection selection,
      _FakeMapNotifier map,
    })
    setup({required Map<String, Post> posts, int? maxEntries}) {
      final fakeSelection = _FakePreviewSelection();
      final fakeMap = _FakeMapNotifier();
      final container = ProviderContainer(
        overrides: [
          clusterPreviewSelectionProvider.overrideWith(() => fakeSelection),
          mapDataProvider.overrideWith(() => fakeMap),
          clusterMediaCacheProvider.overrideWith(
            () => maxEntries == null
                ? _FakeComposeOnly()
                : _FakeComposeOnly(previewImageCacheCap: maxEntries),
          ),
        ],
      );
      addTearDown(container.dispose);
      container
          .read(clusterMediaCacheProvider.notifier)
          .debugSeedSnippets(posts);
      container.listen(
        clusterMediaCacheProvider,
        (_, _) {},
        fireImmediately: true,
      );
      return (container: container, selection: fakeSelection, map: fakeMap);
    }

    void seedThumbnails(
      ProviderContainer container,
      Map<String, Uint8List> bytes,
    ) => container
        .read(clusterMediaCacheProvider.notifier)
        .debugSeedThumbnails(bytes);

    test('nothing composes before image bytes arrive; a bitmap composes once '
        'they do', () async {
      final posts = {'a': _photoPost('a')};
      final (:container, :selection, map: _) = setup(posts: posts);

      selection.set(_selectionOf(['a']));
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();
      expect(
        container.read(clusterMediaCacheProvider).previewImages['a'],
        isNull,
      );

      seedThumbnails(container, {
        'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
      });
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();

      expect(
        container.read(clusterMediaCacheProvider).previewImages['a'],
        isNotNull,
      );
    });

    test('unchanged inputs are not recomposed', () async {
      final posts = {'a': _photoPost('a')};
      final (:container, :selection, map: _) = setup(posts: posts);
      seedThumbnails(container, {
        'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
      });

      selection.set(_selectionOf(['a']));
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();
      final first = container
          .read(clusterMediaCacheProvider)
          .previewImages['a'];
      expect(first, isNotNull);

      // Reselect the same post — nothing relevant changed.
      selection.set(_selectionOf(['a']));
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();

      expect(
        identical(
          first,
          container.read(clusterMediaCacheProvider).previewImages['a'],
        ),
        isTrue,
      );
    });

    test('avatar bytes arriving do not recompose a post', () async {
      final posts = {
        'a': buildPost(
          id: 'a',
          postType: PostType.camera,
          avatar: const SignedMedia(key: 'av', token: 't'),
          image: const SignedMedia(key: 'k1', token: 't'),
        ),
      };
      final (:container, :selection, map: _) = setup(posts: posts);
      seedThumbnails(container, {
        'k1': await _solidPng(40, const ui.Color(0xFF3366CC)),
      });

      selection.set(_selectionOf(['a']));
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();
      final first = container
          .read(clusterMediaCacheProvider)
          .previewImages['a'];
      expect(first, isNotNull);

      // The avatar's bytes land alongside the still-unchanged image bytes,
      // so this post's own composition inputs are unchanged.
      seedThumbnails(container, {
        'av': await _solidPng(20, const ui.Color(0xFF884422)),
      });
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();

      expect(
        identical(
          first,
          container.read(clusterMediaCacheProvider).previewImages['a'],
        ),
        isTrue,
      );
    });

    test('each post composes under its own id', () async {
      final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
      final (:container, :selection, map: _) = setup(posts: posts);
      seedThumbnails(container, {
        'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
      });

      selection.set(_selectionOf(['a']));
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();
      final first = container.read(clusterMediaCacheProvider).previewImages;

      selection.set(_selectionOf(['b']));
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();
      final second = container.read(clusterMediaCacheProvider).previewImages;

      expect(first.keys, ['a']);
      expect(second.keys, containsAll(['a', 'b']));
    });

    test('a composition superseded mid-flight never lands', () async {
      final posts = {'a': _photoPost('a')};
      final bytesA = await _solidPng(40, const ui.Color(0xFF3366CC));
      final bytesB = await _solidPng(40, const ui.Color(0xFF884422));

      final (:container, :selection, map: _) = setup(posts: posts);

      selection.set(_selectionOf(['a']));
      // Two writes to the same key with no await between them: the second
      // sees a-img already pointing at bytesB before bytesA's decode (a
      // genuine async engine round trip) has any chance to finish, so
      // whichever decode lands first, only bytesB's result may win.
      seedThumbnails(container, {'a-img': bytesA});
      seedThumbnails(container, {'a-img': bytesB});
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();

      final image = container
          .read(clusterMediaCacheProvider)
          .previewImages['a'];
      expect(image, isNotNull);
      final raw = await image!.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(raw!.getUint8(0), 0x88);
      expect(raw.getUint8(1), 0x44);
      expect(raw.getUint8(2), 0x22);
    });

    test('a text-only selection never composes anything here -- its card gets '
        'its content from clusterCardBodiesProvider instead', () async {
      final posts = {
        'text-a': buildPost(
          id: 'text-a',
          postType: PostType.textOnly,
          body: 'a body',
        ),
      };
      final (:container, :selection, map: _) = setup(posts: posts);

      selection.set(_selectionOf(['text-a']));
      await container.read(clusterMediaCacheProvider.notifier).whenIdleImages();

      expect(container.read(clusterMediaCacheProvider).previewImages, isEmpty);
    });

    group('retention', () {
      test('a post leaving the selection keeps its bitmap', () async {
        final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
        final (:container, :selection, map: _) = setup(posts: posts);
        seedThumbnails(container, {
          'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
          'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
        });

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();
        final composed = container
            .read(clusterMediaCacheProvider)
            .previewImages['a'];

        selection.set(_selectionOf(['b']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();

        expect(
          identical(
            container.read(clusterMediaCacheProvider).previewImages['a'],
            composed,
          ),
          isTrue,
        );
      });

      test('a reselected post with unchanged inputs reuses the retained bitmap '
          'rather than recomposing', () async {
        final original = settleProfiler;
        settleProfiler = SettleProfiler(enabled: true);
        addTearDown(() => settleProfiler = original);

        final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
        final (:container, :selection, map: _) = setup(posts: posts);
        seedThumbnails(container, {
          'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
          'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
        });

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();
        final composed = container
            .read(clusterMediaCacheProvider)
            .previewImages['a'];
        final composedSoFar = settleProfiler.records.single.compositionsStarted;

        selection.set(_selectionOf(['b']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();
        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();

        expect(
          identical(
            container.read(clusterMediaCacheProvider).previewImages['a'],
            composed,
          ),
          isTrue,
        );
        expect(
          settleProfiler.records.single.compositionsStarted,
          composedSoFar + 1,
        );
      });

      test(
        'a new point set drops the bitmaps of posts it no longer carries',
        () async {
          final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
          final (:container, :selection, :map) = setup(posts: posts);
          seedThumbnails(container, {
            'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
            'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
          });
          map.setNear(_near(['a', 'b']));

          selection.set(_selectionOf(['a', 'b']));
          await container
              .read(clusterMediaCacheProvider.notifier)
              .whenIdleImages();
          expect(
            container.read(clusterMediaCacheProvider).previewImages.keys,
            containsAll(['a', 'b']),
          );

          selection.set(_selectionOf(const []));
          map.setNear(_near(['b']));
          await container
              .read(clusterMediaCacheProvider.notifier)
              .whenIdleImages();

          expect(container.read(clusterMediaCacheProvider).previewImages.keys, [
            'b',
          ]);
        },
      );

      test('a same-content point set resend retains everything', () async {
        final posts = {'a': _photoPost('a')};
        final (:container, :selection, :map) = setup(posts: posts);
        seedThumbnails(container, {
          'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        });
        map.setNear(_near(['a']));

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();
        final composed = container
            .read(clusterMediaCacheProvider)
            .previewImages['a'];

        selection.set(_selectionOf(const []));
        map.setNear(_near(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();

        expect(
          identical(
            container.read(clusterMediaCacheProvider).previewImages['a'],
            composed,
          ),
          isTrue,
        );
      });

      test(
        'a post dropped by a new point set recomposes when it comes back',
        () async {
          final posts = {'a': _photoPost('a')};
          final (:container, :selection, :map) = setup(posts: posts);
          seedThumbnails(container, {
            'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
          });
          map.setNear(_near(['a']));

          selection.set(_selectionOf(['a']));
          await container
              .read(clusterMediaCacheProvider.notifier)
              .whenIdleImages();

          selection.set(_selectionOf(const []));
          map.setNear(_near(const []));
          await container
              .read(clusterMediaCacheProvider.notifier)
              .whenIdleImages();
          expect(
            container.read(clusterMediaCacheProvider).previewImages,
            isEmpty,
          );

          map.setNear(_near(['a']));
          selection.set(_selectionOf(['a']));
          await container
              .read(clusterMediaCacheProvider.notifier)
              .whenIdleImages();

          expect(
            container.read(clusterMediaCacheProvider).previewImages['a'],
            isNotNull,
          );
        },
      );

      test('over the cap, the least recently used bitmap is evicted', () async {
        final posts = {
          for (final id in ['a', 'b', 'c']) id: _photoPost(id),
        };
        final (:container, :selection, map: _) = setup(
          posts: posts,
          maxEntries: 2,
        );
        seedThumbnails(container, {
          for (final id in ['a', 'b', 'c'])
            '$id-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        });

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();
        selection.set(_selectionOf(['b']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();
        // Re-touching 'a' makes 'b' the least recently used, even though 'b'
        // was composed later.
        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();
        selection.set(_selectionOf(['c']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();

        expect(container.read(clusterMediaCacheProvider).previewImages.keys, [
          'a',
          'c',
        ]);
      });
    });

    group('settle profiling', () {
      test('counts every composition attempted, and times each one', () async {
        final original = settleProfiler;
        settleProfiler = SettleProfiler(enabled: true);
        addTearDown(() => settleProfiler = original);

        final posts = {'a': _photoPost('a')};
        final (:container, :selection, map: _) = setup(posts: posts);
        seedThumbnails(container, {
          'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        });

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();

        final record = settleProfiler.records.single;
        expect(record.compositionsStarted, 1);
        expect(record.compositionMs, hasLength(1));
      });

      test('records nothing when disabled', () async {
        final original = settleProfiler;
        settleProfiler = SettleProfiler(enabled: false);
        addTearDown(() => settleProfiler = original);

        final posts = {'a': _photoPost('a')};
        final (:container, :selection, map: _) = setup(posts: posts);
        seedThumbnails(container, {
          'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        });

        selection.set(_selectionOf(['a']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();

        expect(settleProfiler.records, isEmpty);
      });

      test(
        'a resolved text-only selection records no composition here at all -- '
        'it never reaches this notifier',
        () async {
          final original = settleProfiler;
          settleProfiler = SettleProfiler(enabled: true);
          addTearDown(() => settleProfiler = original);

          final posts = {
            'text-a': buildPost(
              id: 'text-a',
              postType: PostType.textOnly,
              body: 'hi',
            ),
          };
          final (:container, :selection, map: _) = setup(posts: posts);

          selection.set(_selectionOf(['text-a']));
          await container
              .read(clusterMediaCacheProvider.notifier)
              .whenIdleImages();

          expect(settleProfiler.records, isEmpty);
        },
      );
    });

    group('flush coalescing', () {
      test('several compositions completing in one window publish once, with '
          'the map containing all of them', () async {
        final posts = {
          for (final id in ['a', 'b', 'c']) id: _photoPost(id),
        };
        final (:container, :selection, map: _) = setup(posts: posts);
        seedThumbnails(container, {
          for (final id in ['a', 'b', 'c'])
            '$id-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        });

        var notifications = 0;
        container.listen(clusterMediaCacheProvider, (_, _) {
          notifications++;
        });

        selection.set(_selectionOf(['a', 'b', 'c']));
        await container
            .read(clusterMediaCacheProvider.notifier)
            .whenIdleImages();

        // Three compositions settled; the per-completion publish that used
        // to fire for each of them is gone, leaving just whenIdle's own.
        expect(notifications, 1);
        expect(
          container.read(clusterMediaCacheProvider).previewImages.keys,
          containsAll(['a', 'b', 'c']),
        );
      });

      test('a composition completing after a flush schedules a new flush — the '
          'later image appears only in the second notification', () async {
        _pumpFrame(); // drain anything left pending by an earlier test

        final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
        final (:container, :selection, map: _) = setup(posts: posts);
        seedThumbnails(container, {
          'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
          'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
        });

        final notifications = <Map<String, ui.Image>>[];
        container.listen(clusterMediaCacheProvider, (_, next) {
          notifications.add(next.previewImages);
        });

        selection.set(_selectionOf(['a']));
        await _awaitScheduledFlush();
        _pumpFrame();
        expect(notifications, hasLength(1));
        expect(notifications.single.containsKey('b'), isFalse);

        selection.set(_selectionOf(['a', 'b']));
        await _awaitScheduledFlush();
        _pumpFrame();
        expect(notifications, hasLength(2));
        expect(notifications.last.containsKey('b'), isTrue);
      });

      test(
        'the scheduled flush after a whenIdle publish is a no-op — same map, '
        'no extra notification',
        () async {
          _pumpFrame(); // drain anything left pending by an earlier test

          final posts = {'a': _photoPost('a')};
          final (:container, :selection, map: _) = setup(posts: posts);
          seedThumbnails(container, {
            'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
          });

          var notifications = 0;
          container.listen(clusterMediaCacheProvider, (_, _) {
            notifications++;
          });

          selection.set(_selectionOf(['a']));
          await container
              .read(clusterMediaCacheProvider.notifier)
              .whenIdleImages();
          expect(notifications, 1);

          // whenIdle published, but the flush that same completion scheduled
          // is still pending — it fires on the next frame regardless.
          _pumpFrame();
          expect(notifications, 1);
        },
      );
    });
  });
}
