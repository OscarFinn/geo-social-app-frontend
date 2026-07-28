import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/cluster_preview_images_provider.dart';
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

class _FakeClusterThumbnail extends ClusterThumbnailNotifier {
  @override
  Map<String, Uint8List> build() => const {};
  void set(Map<String, Uint8List> v) => state = v;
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

PreviewSlotAssignment _selectionOf(Map<String, int> seedToSlot) => (
  selected: [
    for (final id in seedToSlot.keys)
      _cluster(
        id,
        postType: id.startsWith('text') ? PostType.textOnly : PostType.camera,
      ),
  ],
  slots: seedToSlot,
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
  _FakeClusterThumbnail thumbnails,
})
_setup({required Map<String, Post> posts}) {
  final fakeSelection = _FakePreviewSelection();
  final fakeThumbnails = _FakeClusterThumbnail();
  final container = ProviderContainer(
    overrides: [
      previewSelectionProvider.overrideWith(() => fakeSelection),
      clusterSnippetsProvider.overrideWith(() => _FakeClusterSnippets(posts)),
      clusterThumbnailProvider.overrideWith(() => fakeThumbnails),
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
    thumbnails: fakeThumbnails,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a loading bitmap composes before image bytes arrive, then recomposes '
      'once they do', () async {
    final posts = {
      'a': buildPost(
        id: 'a',
        postType: PostType.camera,
        image: const SignedMedia(key: 'k1', token: 't'),
      ),
    };
    final (:container, :selection, :thumbnails) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf({'a': 0}));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    final loading = container.read(clusterPreviewImagesProvider)[0];
    expect(loading, isNotNull);
    expect(loading!.seedId, 'a');

    thumbnails.set({'k1': await _solidPng(40, const ui.Color(0xFF3366CC))});
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    final photo = container.read(clusterPreviewImagesProvider)[0];
    expect(photo, isNotNull);
    expect(identical(photo!.bytes, loading.bytes), isFalse);
  });

  test('unchanged inputs are not recomposed', () async {
    final posts = {'a': buildPost(id: 'a', postType: PostType.camera)};
    final (:container, :selection, :thumbnails) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf({'a': 0}));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
    final first = container.read(clusterPreviewImagesProvider)[0];
    expect(first, isNotNull);

    // Reselect the same seed at the same slot — nothing relevant changed.
    selection.set(_selectionOf({'a': 0}));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
    final second = container.read(clusterPreviewImagesProvider)[0];

    expect(identical(first, second), isTrue);
  });

  test('avatar bytes arriving do not recompose a slot', () async {
    final posts = {
      'a': buildPost(
        id: 'a',
        postType: PostType.camera,
        avatar: const SignedMedia(key: 'av', token: 't'),
        image: const SignedMedia(key: 'k1', token: 't'),
      ),
    };
    final (:container, :selection, :thumbnails) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf({'a': 0}));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
    final first = container.read(clusterPreviewImagesProvider)[0];
    expect(first, isNotNull);

    // The avatar's bytes land while the image's are still outstanding, so the
    // composition's own inputs are unchanged. Recomposing here would cost a
    // full canvas and PNG encode to produce identical bytes.
    thumbnails.set({'av': await _solidPng(20, const ui.Color(0xFF884422))});
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    expect(
      identical(first, container.read(clusterPreviewImagesProvider)[0]),
      isTrue,
    );
  });

  test('a new seed reusing a slot recomposes it', () async {
    final posts = {
      'a': buildPost(id: 'a', postType: PostType.camera),
      'b': buildPost(id: 'b', postType: PostType.camera),
    };
    final (:container, :selection, :thumbnails) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf({'a': 0}));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
    final first = container.read(clusterPreviewImagesProvider)[0];

    selection.set(_selectionOf({'b': 0}));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
    final second = container.read(clusterPreviewImagesProvider)[0];

    expect(identical(first, second), isFalse);
    expect(second!.seedId, 'b');
  });

  test('a composition superseded mid-flight never lands on the slot', () async {
    final posts = {
      'a': buildPost(id: 'a', postType: PostType.camera),
      'b': buildPost(id: 'b', postType: PostType.camera),
    };
    final (:container, :selection, :thumbnails) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    // Slot 0 is reassigned before the first composition settles; whichever
    // future completes first, the superseded seed's bitmap must not win.
    selection.set(_selectionOf({'a': 0}));
    selection.set(_selectionOf({'b': 0}));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    expect(container.read(clusterPreviewImagesProvider)[0]!.seedId, 'b');
  });

  test('a resolved text-only seed composes a text-card bitmap under its '
      'slot, same as a photo seed would', () async {
    final posts = {
      'a': buildPost(
        id: 'a',
        postType: PostType.camera,
        image: const SignedMedia(key: 'k1', token: 't'),
      ),
      'text-b': buildPost(
        id: 'text-b',
        postType: PostType.textOnly,
        body: 'a body',
      ),
    };
    final (:container, :selection, :thumbnails) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);
    thumbnails.set({'k1': await _solidPng(40, const ui.Color(0xFF3366CC))});

    selection.set(_selectionOf({'a': 0, 'text-b': 1}));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    final images = container.read(clusterPreviewImagesProvider);
    expect(images.containsKey(0), isTrue);
    expect(images.containsKey(1), isTrue);
    expect(images[1]!.seedId, 'text-b');
  });

  test('a text-only seed still loading its post gets no slot at all', () async {
    final (:container, :selection, :thumbnails) = _setup(posts: const {});
    await container.read(clusterSnippetsProvider.future);

    selection.set(_selectionOf({'text-a': 0}));
    await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

    expect(
      container.read(clusterPreviewImagesProvider).containsKey(0),
      isFalse,
    );
  });

  group('settle profiling', () {
    test('counts every composition attempted, and times each one', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      final posts = {'a': buildPost(id: 'a', postType: PostType.camera)};
      final (:container, :selection, :thumbnails) = _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);

      selection.set(_selectionOf({'a': 0}));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      final record = settleProfiler.records.single;
      expect(record.compositionsStarted, 1);
      expect(record.compositionMs, hasLength(1));
    });

    test('records nothing when disabled', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: false);
      addTearDown(() => settleProfiler = original);

      final posts = {'a': buildPost(id: 'a', postType: PostType.camera)};
      final (:container, :selection, :thumbnails) = _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);

      selection.set(_selectionOf({'a': 0}));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      expect(settleProfiler.records, isEmpty);
    });

    test('a resolved text-only selection records a composition, same as a '
        'photo seed would', () async {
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
      final (:container, :selection, :thumbnails) = _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);

      selection.set(_selectionOf({'text-a': 0}));
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

      final record = settleProfiler.records.single;
      expect(record.compositionsStarted, 1);
      expect(record.compositionMs, hasLength(1));
    });

    test(
      'a still-loading text-only selection records no composition at all',
      () async {
        final original = settleProfiler;
        settleProfiler = SettleProfiler(enabled: true);
        addTearDown(() => settleProfiler = original);

        final (:container, :selection, :thumbnails) = _setup(posts: const {});
        await container.read(clusterSnippetsProvider.future);

        selection.set(_selectionOf({'text-a': 0}));
        await container.read(clusterPreviewImagesProvider.notifier).whenIdle();

        expect(settleProfiler.records, isEmpty);
      },
    );
  });
}
