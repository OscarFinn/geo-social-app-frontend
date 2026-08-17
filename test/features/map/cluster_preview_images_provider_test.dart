import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/cluster_preview_images_provider.dart';
import 'package:geo_social/features/map/cluster_snippets_provider.dart';
import 'package:geo_social/features/map/cluster_thumbnail_provider.dart';
import 'package:geo_social/features/map/drill_focal_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';

import '../../support/fixtures.dart';

class _FakePreviewSelection extends PreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
  void set(List<MarkerCluster> v) => state = v;
}

class _FakeClusterSnippets extends ClusterSnippetsNotifier {
  _FakeClusterSnippets(this._posts);
  final Map<String, Post> _posts;
  @override
  Future<Map<String, Post>> build() async => _posts;
  void set(Map<String, Post> v) => state = AsyncData(v);
}

/// Merges into the held map on every [set] call, matching the real
/// [ClusterThumbnailNotifier]'s stable-reference additive cache -- an
/// unrelated key landing (e.g. an avatar) must never make an already-fetched
/// key disappear.
class _FakeClusterThumbnail extends ClusterThumbnailNotifier {
  @override
  Map<String, Uint8List> build() => const {};
  void set(Map<String, Uint8List> v) => state = {...state, ...v};
}

class _FakeStickyLeaders extends DrillStickyLeadersNotifier {
  @override
  Map<String, String> build() => const {};
  void set(Map<String, String> v) => state = v;
}

class _FakePagedPosts extends PagedPostsNotifier {
  _FakePagedPosts(this._posts);
  final List<Post> _posts;
  @override
  Future<PagedPostsState> build() async =>
      PagedPostsState(posts: _posts, totalCount: _posts.length);
}

class _FakeMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();
  void setNear(NearPointColumns near) => state = state.copyWith(near: near);
}

MarkerCluster _cluster(String seedId, {PostType postType = PostType.camera}) =>
    MarkerCluster(
      seed: NearPoint(
        id: seedId,
        lat: 0,
        lng: 0,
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
      centroid: (lat: 0, lng: 0),
    );

/// A selection over [ids], in order.
List<MarkerCluster> _selectionOf(List<String> ids) => [
  for (final id in ids)
    _cluster(
      id,
      postType: id.startsWith('text') ? PostType.textOnly : PostType.camera,
    ),
];

/// A camera post whose image key is `'$id-img'`, so a caller only has to
/// hand the matching key to [_photoBytes]/thumbnails to make it composable.
Post _photoPost(String id) => buildPost(
  id: id,
  postType: PostType.camera,
  image: SignedMedia(key: '$id-img', token: 't'),
);

/// A point set carrying exactly [ids]. Every call returns a fresh instance,
/// which is what a generation change looks like to anything comparing `near`
/// by identity.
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

({
  ProviderContainer container,
  _FakePreviewSelection selection,
  _FakeClusterSnippets snippets,
  _FakeClusterThumbnail thumbnails,
  _FakeMapNotifier map,
})
_setup({required Map<String, Post> posts, int? maxEntries}) {
  final fakeSelection = _FakePreviewSelection();
  final fakeSnippets = _FakeClusterSnippets(posts);
  final fakeThumbnails = _FakeClusterThumbnail();
  final fakeMap = _FakeMapNotifier();
  final container = ProviderContainer(
    overrides: [
      previewSelectionProvider.overrideWith(() => fakeSelection),
      clusterSnippetsProvider.overrideWith(() => fakeSnippets),
      clusterThumbnailProvider.overrideWith(() => fakeThumbnails),
      mapDataProvider.overrideWith(() => fakeMap),
      if (maxEntries != null)
        clusterPreviewImagesProvider.overrideWith(
          () => ClusterPreviewImagesNotifier(maxEntries: maxEntries),
        ),
    ],
  );
  addTearDown(container.dispose);
  container.listen(
    clusterPreviewImagesProvider,
    (_, _) {},
    fireImmediately: true,
  );
  return (
    container: container,
    selection: fakeSelection,
    snippets: fakeSnippets,
    thumbnails: fakeThumbnails,
    map: fakeMap,
  );
}

/// Fires exactly one frame so the notifier's scheduled flush (registered via
/// `SchedulerBinding.scheduleFrameCallback`) runs, without a widget tree.
/// Also drains any callback left pending by an earlier test, so each
/// frame-driven test starts from a clean scheduler.
void _pumpFrame() {
  SchedulerBinding.instance
    ..handleBeginFrame(Duration.zero)
    ..handleDrawFrame();
}

/// Real (non-fake) wait for the notifier's next composition to reach a
/// flush — polls for a registered frame callback rather than the
/// notifier's private state, since composing does genuine async engine
/// work a plain `test()` binding can't fast-forward.
Future<void> _awaitScheduledFlush() async {
  while (SchedulerBinding.instance.transientCallbackCount == 0) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'nothing composes before image bytes arrive; a bitmap composes once '
    'they do',
    () async {
      final posts = {'a': _photoPost('a')};
      final (:container, :selection, snippets: _, :thumbnails, map: _) =
          _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);

      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      expect(container.read(clusterPreviewImagesProvider)['a'], isNull);

      thumbnails.set({'a-img': await _solidPng(40, const ui.Color(0xFF3366CC))});
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      expect(container.read(clusterPreviewImagesProvider)['a'], isNotNull);
    },
  );

  test('unchanged inputs are not recomposed', () async {
    final posts = {'a': _photoPost('a')};
    final (:container, :selection, snippets: _, :thumbnails, map: _) = _setup(
      posts: posts,
    );
    await container.read(clusterSnippetsProvider.future);
    thumbnails.set({'a-img': await _solidPng(40, const ui.Color(0xFF3366CC))});

    selection.set(_selectionOf(['a']));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
    final first = container.read(clusterPreviewImagesProvider)['a'];
    expect(first, isNotNull);

    // Reselect the same post — nothing relevant changed.
    selection.set(_selectionOf(['a']));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    expect(
      identical(first, container.read(clusterPreviewImagesProvider)['a']),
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
    final (:container, :selection, snippets: _, :thumbnails, map: _) =
        _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);
    thumbnails.set({'k1': await _solidPng(40, const ui.Color(0xFF3366CC))});

    selection.set(_selectionOf(['a']));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
    final first = container.read(clusterPreviewImagesProvider)['a'];
    expect(first, isNotNull);

    // The avatar's bytes land alongside the still-unchanged image bytes, so
    // this post's own composition inputs are unchanged. Recomposing here
    // would cost a full decode to produce an identical bitmap.
    thumbnails.set({'av': await _solidPng(20, const ui.Color(0xFF884422))});
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    expect(
      identical(first, container.read(clusterPreviewImagesProvider)['a']),
      isTrue,
    );
  });

  test('each post composes under its own id', () async {
    final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
    final (:container, :selection, snippets: _, :thumbnails, map: _) = _setup(
      posts: posts,
    );
    await container.read(clusterSnippetsProvider.future);
    thumbnails.set({
      'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
      'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
    });

    selection.set(_selectionOf(['a']));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
    final first = container.read(clusterPreviewImagesProvider);

    selection.set(_selectionOf(['b']));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
    final second = container.read(clusterPreviewImagesProvider);

    expect(first.keys, ['a']);
    expect(second.keys, containsAll(['a', 'b']));
  });

  test('a composition superseded mid-flight never lands', () async {
    final posts = {'a': _photoPost('a')};
    final bytesA = await _solidPng(40, const ui.Color(0xFF3366CC));
    final bytesB = await _solidPng(40, const ui.Color(0xFF884422));

    final (:container, :selection, snippets: _, :thumbnails, map: _) =
        _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf(['a']));
    // Two writes to the same key with no await between them: the second
    // build sees a-img already pointing at bytesB before bytesA's decode
    // (a genuine async engine round trip) has any chance to finish, so
    // whichever decode lands first, only bytesB's result may win.
    thumbnails.set({'a-img': bytesA});
    thumbnails.set({'a-img': bytesB});
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    final image = container.read(clusterPreviewImagesProvider)['a'];
    expect(image, isNotNull);
    final raw = await image!.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(raw!.getUint8(0), 0x88);
    expect(raw.getUint8(1), 0x44);
    expect(raw.getUint8(2), 0x22);
  });

  test('a text-only selection never composes anything here -- its card gets '
      'its content from cardBodiesProvider instead', () async {
    final posts = {
      'text-a': buildPost(
        id: 'text-a',
        postType: PostType.textOnly,
        body: 'a body',
      ),
    };
    final (:container, :selection, snippets: _, thumbnails: _, map: _) =
        _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf(['text-a']));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    expect(container.read(clusterPreviewImagesProvider), isEmpty);
  });

  group('retention', () {
    test('a post leaving the selection keeps its bitmap', () async {
      final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
      final (:container, :selection, snippets: _, :thumbnails, map: _) =
          _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);
      thumbnails.set({
        'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
      });

      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      final composed = container.read(clusterPreviewImagesProvider)['a'];

      selection.set(_selectionOf(['b']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      expect(
        identical(container.read(clusterPreviewImagesProvider)['a'], composed),
        isTrue,
      );
    });

    test('a reselected post with unchanged inputs reuses the retained bitmap '
        'rather than recomposing', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
      final (:container, :selection, snippets: _, :thumbnails, map: _) =
          _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);
      thumbnails.set({
        'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
      });

      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      final composed = container.read(clusterPreviewImagesProvider)['a'];
      final composedSoFar = settleProfiler.records.single.compositionsStarted;

      selection.set(_selectionOf(['b']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      expect(
        identical(container.read(clusterPreviewImagesProvider)['a'], composed),
        isTrue,
      );
      // 'b' composed once; 'a' did not compose again.
      expect(
        settleProfiler.records.single.compositionsStarted,
        composedSoFar + 1,
      );
    });

    test('a new point set drops the bitmaps of posts it no longer carries', () async {
      final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
      final (:container, :selection, snippets: _, :thumbnails, :map) = _setup(
        posts: posts,
      );
      await container.read(clusterSnippetsProvider.future);
      thumbnails.set({
        'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
      });
      map.setNear(_near(['a', 'b']));

      selection.set(_selectionOf(['a', 'b']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      expect(
        container.read(clusterPreviewImagesProvider).keys,
        containsAll(['a', 'b']),
      );

      selection.set(_selectionOf(const []));
      map.setNear(_near(['b']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      expect(container.read(clusterPreviewImagesProvider).keys, ['b']);
    });

    test('a same-content point set resend retains everything', () async {
      final posts = {'a': _photoPost('a')};
      final (:container, :selection, snippets: _, :thumbnails, :map) = _setup(
        posts: posts,
      );
      await container.read(clusterSnippetsProvider.future);
      thumbnails.set({'a-img': await _solidPng(40, const ui.Color(0xFF3366CC))});
      map.setNear(_near(['a']));

      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      final composed = container.read(clusterPreviewImagesProvider)['a'];

      selection.set(_selectionOf(const []));
      map.setNear(_near(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      expect(
        identical(container.read(clusterPreviewImagesProvider)['a'], composed),
        isTrue,
      );
    });

    test('a post dropped by a new point set recomposes when it comes back',
        () async {
      final posts = {'a': _photoPost('a')};
      final (:container, :selection, snippets: _, :thumbnails, :map) = _setup(
        posts: posts,
      );
      await container.read(clusterSnippetsProvider.future);
      thumbnails.set({'a-img': await _solidPng(40, const ui.Color(0xFF3366CC))});
      map.setNear(_near(['a']));

      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      selection.set(_selectionOf(const []));
      map.setNear(_near(const []));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      expect(container.read(clusterPreviewImagesProvider), isEmpty);

      map.setNear(_near(['a']));
      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      expect(container.read(clusterPreviewImagesProvider)['a'], isNotNull);
    });

    test('over the cap, the least recently used bitmap is evicted', () async {
      final posts = {
        for (final id in ['a', 'b', 'c']) id: _photoPost(id),
      };
      final (:container, :selection, snippets: _, :thumbnails, map: _) =
          _setup(posts: posts, maxEntries: 2);
      await container.read(clusterSnippetsProvider.future);
      thumbnails.set({
        for (final id in ['a', 'b', 'c'])
          '$id-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
      });

      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      selection.set(_selectionOf(['b']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      // Re-touching 'a' makes 'b' the least recently used, even though 'b'
      // was composed later.
      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      selection.set(_selectionOf(['c']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      expect(container.read(clusterPreviewImagesProvider).keys, ['a', 'c']);
    });
  });

  group('settle profiling', () {
    test('counts every composition attempted, and times each one', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      final posts = {'a': _photoPost('a')};
      final (:container, :selection, snippets: _, :thumbnails, map: _) =
          _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);
      thumbnails.set({'a-img': await _solidPng(40, const ui.Color(0xFF3366CC))});

      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      final record = settleProfiler.records.single;
      expect(record.compositionsStarted, 1);
      expect(record.compositionMs, hasLength(1));
    });

    test('records nothing when disabled', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: false);
      addTearDown(() => settleProfiler = original);

      final posts = {'a': _photoPost('a')};
      final (:container, :selection, snippets: _, :thumbnails, map: _) =
          _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);
      thumbnails.set({'a-img': await _solidPng(40, const ui.Color(0xFF3366CC))});

      selection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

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
        final (:container, :selection, snippets: _, thumbnails: _, map: _) =
            _setup(posts: posts);
        await container.read(clusterSnippetsProvider.future);

        selection.set(_selectionOf(['text-a']));
        await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

        expect(settleProfiler.records, isEmpty);
      },
    );
  });

  group('flush coalescing', () {
    test(
      'several compositions completing in one window publish once, with '
      'the map containing all of them',
      () async {
        final posts = {
          for (final id in ['a', 'b', 'c']) id: _photoPost(id),
        };
        final (:container, :selection, snippets: _, :thumbnails, map: _) =
            _setup(posts: posts);
        await container.read(clusterSnippetsProvider.future);
        thumbnails.set({
          for (final id in ['a', 'b', 'c'])
            '$id-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
        });

        var notifications = 0;
        container.listen(clusterPreviewImagesProvider, (_, _) {
          notifications++;
        });

        selection.set(_selectionOf(['a', 'b', 'c']));
        await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

        // Three compositions settled; the per-completion publish that used
        // to fire for each of them is gone, leaving just whenIdle's own.
        expect(notifications, 1);
        expect(
          container.read(clusterPreviewImagesProvider).keys,
          containsAll(['a', 'b', 'c']),
        );
      },
    );

    test(
      'a composition completing after a flush schedules a new flush — the '
      'later image appears only in the second notification',
      () async {
        _pumpFrame(); // drain anything left pending by an earlier test

        final posts = {'a': _photoPost('a'), 'b': _photoPost('b')};
        final (:container, :selection, snippets: _, :thumbnails, map: _) =
            _setup(posts: posts);
        await container.read(clusterSnippetsProvider.future);
        thumbnails.set({
          'a-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
          'b-img': await _solidPng(40, const ui.Color(0xFF884422)),
        });

        final notifications = <Map<String, ui.Image>>[];
        container.listen(clusterPreviewImagesProvider, (_, next) {
          notifications.add(next);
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
      },
    );

    test(
      'the scheduled flush after a whenIdle publish is a no-op — same map, '
      'no extra notification',
      () async {
        _pumpFrame(); // drain anything left pending by an earlier test

        final posts = {'a': _photoPost('a')};
        final (:container, :selection, snippets: _, :thumbnails, map: _) =
            _setup(posts: posts);
        await container.read(clusterSnippetsProvider.future);
        thumbnails.set({'a-img': await _solidPng(40, const ui.Color(0xFF3366CC))});

        var notifications = 0;
        container.listen(clusterPreviewImagesProvider, (_, _) {
          notifications++;
        });

        selection.set(_selectionOf(['a']));
        await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
        expect(notifications, 1);

        // whenIdle published, but the flush that same completion scheduled
        // is still pending — it fires on the next frame regardless.
        _pumpFrame();
        expect(notifications, 1);
      },
    );
  });

  test(
    "a sticky leader post's photo decodes and lands under its cluster's "
    "seed id",
    () async {
      final seedPost = _photoPost('a');
      final stickyPost = _photoPost('a2');
      final fakeSelection = _FakePreviewSelection();
      final fakeSticky = _FakeStickyLeaders();
      final fakeThumbnails = _FakeClusterThumbnail();
      final container = ProviderContainer(
        overrides: [
          previewSelectionProvider.overrideWith(() => fakeSelection),
          clusterSnippetsProvider.overrideWith(
            () => _FakeClusterSnippets({'a': seedPost}),
          ),
          clusterThumbnailProvider.overrideWith(() => fakeThumbnails),
          mapDataProvider.overrideWith(() => _FakeMapNotifier()),
          drillStickyLeadersProvider.overrideWith(() => fakeSticky),
          pagedPostsProvider.overrideWith(
            () => _FakePagedPosts([seedPost, stickyPost]),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(pagedPostsProvider, (_, _) {});
      await container.read(clusterSnippetsProvider.future);
      await container.read(pagedPostsProvider.future);
      container.read(drillStickyLeadersProvider);
      container.read(previewSelectionProvider);
      container.listen(
        clusterPreviewImagesProvider,
        (_, _) {},
        fireImmediately: true,
      );

      fakeThumbnails.set({
        'a2-img': await _solidPng(40, const ui.Color(0xFF3366CC)),
      });
      fakeSticky.set({'a': 'a2'});
      fakeSelection.set(_selectionOf(['a']));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      expect(container.read(clusterPreviewImagesProvider)['a'], isNotNull);
    },
  );
}
