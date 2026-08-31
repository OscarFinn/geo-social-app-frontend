import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/cluster_media_cache_provider.dart';
import 'package:geo_social/features/map/drill_focal_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';

import '../../support/fixtures.dart';

class _FakeClusters extends ClustersNotifier {
  @override
  List<MarkerCluster> build() => const [];
  void set(List<MarkerCluster> v) => state = v;
}

class _FakePreviewSelection extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
  void set(List<MarkerCluster> v) => state = v;
}

/// Skips both network fetches -- [_posts] seeds the snippet cache directly
/// on build, synchronously (no fake-async flush needed to observe it).
class _FakeClusterMediaCache extends ClusterMediaCacheNotifier {
  _FakeClusterMediaCache(this._posts);
  final Map<String, Post> _posts;

  @override
  void fetchSnippets() {}
  @override
  void fetchThumbnails() {}

  @override
  ClusterMediaCacheState build() {
    super.build();
    debugSeedSnippets(_posts);
    return state;
  }
}

class _FakePagedPosts extends PostsPagedNotifier {
  _FakePagedPosts(this._state);
  final PostsPagedState _state;
  @override
  Future<PostsPagedState> build() async => _state;
}

class _FakeMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();
}

NearPoint _point(String id) => NearPoint(
  id: id,
  lat: 51.5,
  lng: -0.1,
  score: 0,
  publishedAt: DateTime.utc(2026, 1, 1),
  visibility: Visibility.public,
  isFriend: false,
  isOwn: false,
  postType: PostType.textOnly,
);

MarkerCluster _cluster(
  String leaderId, {
  List<String>? memberIds,
  ({double lat, double lng}) centroid = const (lat: 51.5, lng: -0.1),
}) => MarkerCluster(
  leader: _point(leaderId),
  count: (memberIds ?? [leaderId]).length,
  radiusMetres: 100,
  spread: 0,
  memberIds: memberIds ?? [leaderId],
  hull: const [],
  centroid: centroid,
);

ClusterEntry _drillEntry(String leaderId, List<String> memberIds) =>
    ClusterEntry(
      leaderId: leaderId,
      memberIds: memberIds,
      lat: 51.5,
      lng: -0.1,
      leaderLat: 51.5,
      leaderLng: -0.1,
    );

const _kPostDetail = PostDetailEntry(
  postId: 'p1',
  siblingIds: ['p1'],
  lat: 51.5,
  lng: -0.1,
  hasPhoto: false,
);

void main() {
  group('postClusterLookup', () {
    test('maps every member id to its cluster seed id', () {
      final lookup = postClusterLookup([
        _cluster('a', memberIds: ['a', 'a2', 'a3']),
        _cluster('b', memberIds: ['b', 'b2']),
      ]);

      expect(lookup, {'a': 'a', 'a2': 'a', 'a3': 'a', 'b': 'b', 'b2': 'b'});
    });

    test('an empty cluster list yields an empty lookup', () {
      expect(postClusterLookup(const []), isEmpty);
    });
  });

  group('focalCoordinatorProvider — focal post', () {
    // The debounce timer only tracks while a drill is open — nothing outside
    // a drill ever observes it (see focalClusterIdProvider and
    // clusterDisplayPostsProvider, both drill-scoped or sticky-leader-only),
    // and the coordinator's own build() gates it on drillScope so an
    // always-on watcher like clusterDisplayPostsProvider can't force a
    // debounce timer to start with no drill open.
    // A settle now also attempts a sticky-leader claim, which reads
    // clustersProvider -- fake it, same as every other group below that
    // opens a drill, so it never reaches the real (auth-backed) notifier.
    ProviderContainer openDrillContainer() {
      final container = ProviderContainer(
        overrides: [clustersProvider.overrideWith(() => _FakeClusters())],
      );
      container
          .read(panelStackProvider.notifier)
          .push(_drillEntry('a', ['a', 'a2']));
      return container;
    }

    test('does not react within the rest window', () {
      fakeAsync((async) {
        final container = openDrillContainer();
        addTearDown(container.dispose);
        container.read(focalCoordinatorProvider); // starts listening

        container.read(focalPostProvider.notifier).publish('a');
        async.elapse(const Duration(milliseconds: kFocalMarkerRestMs - 1));

        expect(container.read(focalCoordinatorProvider).focalPost, isNull);
      });
    });

    test('publishes the rested value exactly once the window elapses', () {
      fakeAsync((async) {
        final container = openDrillContainer();
        addTearDown(container.dispose);
        container.read(focalCoordinatorProvider);
        var notifications = 0;
        container.listen(
          focalCoordinatorProvider.select((s) => s.focalPost),
          (_, _) => notifications++,
        );

        container.read(focalPostProvider.notifier).publish('a');
        async.elapse(const Duration(milliseconds: kFocalMarkerRestMs));

        expect(container.read(focalCoordinatorProvider).focalPost, 'a');
        expect(notifications, 1);
      });
    });

    test('a change inside the window resets the wait -- only the last '
        'value lands', () {
      fakeAsync((async) {
        final container = openDrillContainer();
        addTearDown(container.dispose);
        container.read(focalCoordinatorProvider);
        var notifications = 0;
        container.listen(
          focalCoordinatorProvider.select((s) => s.focalPost),
          (_, _) => notifications++,
        );

        container.read(focalPostProvider.notifier).publish('a');
        async.elapse(const Duration(milliseconds: kFocalMarkerRestMs ~/ 2));
        container.read(focalPostProvider.notifier).publish('b');
        async.elapse(const Duration(milliseconds: kFocalMarkerRestMs));

        expect(container.read(focalCoordinatorProvider).focalPost, 'b');
        expect(notifications, 1);
      });
    });

    test('no drill open: publishing never starts a timer or updates '
        'focalPost', () {
      fakeAsync((async) {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(focalCoordinatorProvider);

        container.read(focalPostProvider.notifier).publish('a');
        async.elapse(const Duration(milliseconds: kFocalMarkerRestMs));

        expect(container.read(focalCoordinatorProvider).focalPost, isNull);
      });
    });
  });

  group('focalClusterIdProvider', () {
    ({ProviderContainer container, _FakeClusters clusters}) setup() {
      final fakeClusters = _FakeClusters();
      final container = ProviderContainer(
        overrides: [clustersProvider.overrideWith(() => fakeClusters)],
      );
      addTearDown(container.dispose);
      container.read(clustersProvider); // forces build() before any .set()
      return (container: container, clusters: fakeClusters);
    }

    test('null with no drill open, even once focus rests', () {
      fakeAsync((async) {
        final (:container, :clusters) = setup();
        clusters.set([
          _cluster('a', memberIds: ['a']),
        ]);
        container.read(focalClusterIdProvider);

        container.read(focalPostProvider.notifier).publish('a');
        async.elapse(const Duration(milliseconds: kFocalMarkerRestMs));

        expect(container.read(focalClusterIdProvider), isNull);
      });
    });

    test(
      'resolves the owning cluster once a drill is open and focus rests',
      () {
        fakeAsync((async) {
          final (:container, :clusters) = setup();
          clusters.set([
            _cluster('a', memberIds: ['a', 'a2']),
          ]);
          container
              .read(panelStackProvider.notifier)
              .push(_drillEntry('a', ['a', 'a2']));
          container.read(focalClusterIdProvider);

          container.read(focalPostProvider.notifier).publish('a2');
          async.elapse(const Duration(milliseconds: kFocalMarkerRestMs));

          expect(container.read(focalClusterIdProvider), 'a');
        });
      },
    );
  });

  group('focalCoordinatorProvider — sticky leaders', () {
    ({ProviderContainer container, _FakeClusters clusters}) setup() {
      final fakeClusters = _FakeClusters();
      final container = ProviderContainer(
        overrides: [clustersProvider.overrideWith(() => fakeClusters)],
      );
      addTearDown(container.dispose);
      container.read(clustersProvider); // forces build() before any .set()
      return (container: container, clusters: fakeClusters);
    }

    void openDrill(
      ProviderContainer container,
      String leaderId,
      List<String> members,
    ) {
      container
          .read(panelStackProvider.notifier)
          .push(_drillEntry(leaderId, members));
    }

    void rest(FakeAsync async, ProviderContainer container, String postId) {
      container.read(focalPostProvider.notifier).publish(postId);
      async.elapse(const Duration(milliseconds: kFocalMarkerRestMs));
    }

    test('a rested focal post makes its cluster own it', () {
      fakeAsync((async) {
        final (:container, :clusters) = setup();
        clusters.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        openDrill(container, 'a', ['a', 'a2']);
        container.read(focalCoordinatorProvider);

        rest(async, container, 'a2');

        expect(container.read(focalCoordinatorProvider).stickyLeaders, {
          'a': 'a2',
        });
      });
    });

    test('ownership survives focus moving to a different cluster', () {
      fakeAsync((async) {
        final (:container, :clusters) = setup();
        clusters.set([
          _cluster('a', memberIds: ['a', 'a2']),
          _cluster('b', memberIds: ['b']),
        ]);
        openDrill(container, 'a', ['a', 'a2', 'b']);
        container.read(focalCoordinatorProvider);

        rest(async, container, 'a2');
        rest(async, container, 'b');

        // 'a' keeps its owner even though focus has since rested elsewhere;
        // 'b' additionally owns itself, its own focal landing.
        expect(
          container.read(focalCoordinatorProvider).stickyLeaders['a'],
          'a2',
        );
      });
    });

    test('resets to empty when the drill closes', () {
      fakeAsync((async) {
        final (:container, :clusters) = setup();
        clusters.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        openDrill(container, 'a', ['a', 'a2']);
        container.read(focalCoordinatorProvider);
        rest(async, container, 'a2');
        expect(
          container.read(focalCoordinatorProvider).stickyLeaders,
          isNotEmpty,
        );

        container.read(panelStackProvider.notifier).pop();

        expect(container.read(focalCoordinatorProvider).stickyLeaders, isEmpty);
      });
    });

    test('resets when the drill root changes to a different cluster', () {
      fakeAsync((async) {
        final (:container, :clusters) = setup();
        clusters.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        openDrill(container, 'a', ['a', 'a2']);
        container.read(focalCoordinatorProvider);
        rest(async, container, 'a2');
        expect(
          container.read(focalCoordinatorProvider).stickyLeaders,
          isNotEmpty,
        );

        container
            .read(panelStackProvider.notifier)
            .replaceDrillRoot(_drillEntry('c', ['c', 'c2']));

        expect(container.read(focalCoordinatorProvider).stickyLeaders, isEmpty);
      });
    });

    test('survives a post detail pushed over the drill', () {
      fakeAsync((async) {
        final (:container, :clusters) = setup();
        clusters.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        openDrill(container, 'a', ['a', 'a2']);
        container.read(focalCoordinatorProvider);
        rest(async, container, 'a2');

        container.read(panelStackProvider.notifier).push(_kPostDetail);

        expect(container.read(focalCoordinatorProvider).stickyLeaders, {
          'a': 'a2',
        });
      });
    });
  });

  group('clusterDisplayPostsProvider', () {
    ({
      ProviderContainer container,
      _FakePreviewSelection selection,
      _FakeClusters clusters,
    })
    setup({
      required Map<String, Post> seedPosts,
      required List<Post> pagedPosts,
    }) {
      final fakeSelection = _FakePreviewSelection();
      final fakeClusters = _FakeClusters();
      final container = ProviderContainer(
        overrides: [
          clusterPreviewSelectionProvider.overrideWith(() => fakeSelection),
          // The merged notifier always watches mapDataProvider for the
          // image-compose stage's eviction check -- fake it so the real
          // notifier's GPS/location plugin calls never run here.
          mapDataProvider.overrideWith(() => _FakeMapNotifier()),
          clusterMediaCacheProvider.overrideWith(
            () => _FakeClusterMediaCache(seedPosts),
          ),
          clustersProvider.overrideWith(() => fakeClusters),
          postsPagedProvider.overrideWith(
            () => _FakePagedPosts(
              PostsPagedState(posts: pagedPosts, totalCount: pagedPosts.length),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      // Forces build() before any .set() call, and pins the autoDispose
      // postsPagedProvider alive for the container's life.
      container.read(clustersProvider);
      container.read(clusterPreviewSelectionProvider);
      container.listen(postsPagedProvider, (_, _) {});
      return (
        container: container,
        selection: fakeSelection,
        clusters: fakeClusters,
      );
    }

    test('defaults to the cluster seed post with no sticky leader', () async {
      final seedPost = buildPost(id: 'a', body: 'seed body');
      final (:container, :selection, clusters: _) = setup(
        seedPosts: {'a': seedPost},
        pagedPosts: const [],
      );

      selection.set([
        _cluster('a', memberIds: ['a', 'a2']),
      ]);

      expect(container.read(clusterDisplayPostsProvider), {'a': seedPost});
    });

    test("a sticky leader post overrides the cluster's own seed post", () {
      fakeAsync((async) {
        final seedPost = buildPost(id: 'a', body: 'seed body');
        final stickyPost = buildPost(id: 'a2', body: 'sticky body');
        final (:container, :selection, :clusters) = setup(
          seedPosts: {'a': seedPost},
          pagedPosts: [seedPost, stickyPost],
        );
        container.read(clusterMediaCacheProvider);
        clusters.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        selection.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('a', ['a', 'a2']));
        container.read(focalCoordinatorProvider);
        container.read(focalPostProvider.notifier).publish('a2');
        async.elapse(const Duration(milliseconds: kFocalMarkerRestMs));

        expect(container.read(clusterDisplayPostsProvider), {'a': stickyPost});
      });
    });

    test('a sticky leader post whose own content is a photo resolves as-is -- '
        'the type switch is the display pipeline\'s job downstream, not this '
        'provider\'s', () {
      fakeAsync((async) {
        final seedPost = buildPost(id: 'a', postType: PostType.textOnly);
        final stickyPost = buildPost(
          id: 'a2',
          postType: PostType.camera,
          image: media('a2-img'),
        );
        final (:container, :selection, :clusters) = setup(
          seedPosts: {'a': seedPost},
          pagedPosts: [seedPost, stickyPost],
        );
        container.read(clusterMediaCacheProvider);
        clusters.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        selection.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('a', ['a', 'a2']));
        container.read(focalCoordinatorProvider);
        container.read(focalPostProvider.notifier).publish('a2');
        async.elapse(const Duration(milliseconds: kFocalMarkerRestMs));

        expect(
          container.read(clusterDisplayPostsProvider)['a']?.postType,
          PostType.camera,
        );
      });
    });

    test('a sticky post id absent from postsPagedProvider falls back to '
        "the cluster's own seed post", () {
      fakeAsync((async) {
        final seedPost = buildPost(id: 'a', body: 'seed body');
        final (:container, :selection, :clusters) = setup(
          seedPosts: {'a': seedPost},
          pagedPosts: const [], // sticky post never resolved here
        );
        container.read(clusterMediaCacheProvider);
        clusters.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        selection.set([
          _cluster('a', memberIds: ['a', 'a2']),
        ]);
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('a', ['a', 'a2']));
        container.read(focalCoordinatorProvider);
        container.read(focalPostProvider.notifier).publish('a2');
        async.elapse(const Duration(milliseconds: kFocalMarkerRestMs));

        expect(container.read(clusterDisplayPostsProvider), {'a': seedPost});
      });
    });
  });
}
