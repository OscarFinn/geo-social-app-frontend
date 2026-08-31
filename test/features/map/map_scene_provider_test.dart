import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/engines/mercator.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/features/map/camera_viewport_provider.dart';
import 'package:geo_social/features/map/cluster_media_cache_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/drill_focal_provider.dart';
import 'package:geo_social/features/map/drill_ghosts_provider.dart';
import 'package:geo_social/features/map/map_scene_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/camera_live_provider.dart';
import 'package:geo_social/features/map/camera_settled_provider.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geolocator/geolocator.dart';

import '../../support/fixtures.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

class _FakePreviewSelection extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
  void set(List<MarkerCluster> v) => state = v;
}

/// Skips both network fetches; [snippets]/[previewImages] seed their caches
/// directly. composeImages' own real logic never overwrites a seeded bitmap
/// -- there are no thumbnail bytes for it to react to -- so retention/
/// eviction here still follows the real rules.
class _FakeClusterMediaCache extends ClusterMediaCacheNotifier {
  _FakeClusterMediaCache({
    this.snippets = const {},
    this.previewImages = const {},
  });
  final Map<String, Post> snippets;
  final Map<String, ui.Image> previewImages;

  @override
  void fetchSnippets() {}
  @override
  void fetchThumbnails() {}

  @override
  ClusterMediaCacheState build() {
    super.build();
    // Unconditional: state isn't initialized until something assigns it
    // during this build, and both debugSeed* calls do that internally --
    // gating on non-empty would leave state unset for an all-empty fake.
    debugSeedSnippets(snippets);
    debugSeedPreviewImages(previewImages);
    return state;
  }
}

Future<ui.Image> _tinyImage() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder);
  final picture = recorder.endRecording();
  return picture.toImage(1, 1);
}

class _FakeStickyLeaders extends FocalCoordinatorNotifier {
  @override
  FocalCoordinatorState build() =>
      const FocalCoordinatorState(focalPost: null, stickyLeaders: {});
  void set(Map<String, String> v) => state = FocalCoordinatorState(
    focalPost: state.focalPost,
    stickyLeaders: v,
  );
}

class _FakePagedPosts extends PostsPagedNotifier {
  _FakePagedPosts(this._posts);
  final List<Post> _posts;
  @override
  Future<PostsPagedState> build() async =>
      PostsPagedState(posts: _posts, totalCount: _posts.length);
}

class _FakeMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();
  void set(MapState v) => state = v;
}

// Drives clustersProvider's value directly (mapSceneProvider sorts by radius,
// so give distinct radii where order matters). Extends the real notifier type
// so overrideWith type-checks, without any of its worker/memo machinery.
class _FakeClusters extends ClustersNotifier {
  @override
  List<MarkerCluster> build() => [];
  void set(List<MarkerCluster> v) => state = v;
}

// Pins cameraViewportProvider to a fixed value for the life of the container,
// rather than the real notifier's null-until-idle build.
class _FixedCameraViewport extends CameraViewportNotifier {
  _FixedCameraViewport(this._bounds);
  final ViewportBounds? _bounds;
  @override
  ViewportBounds? build() => _bounds;
}

// Pins cameraLiveProvider's quad and/or pose to fixed values, rather than
// the real notifier's null-until-first-publish build. Either half left
// unset stays null, matching leaving the old separate provider
// un-overridden.
class _FixedCameraLive extends CameraLiveNotifier {
  _FixedCameraLive({this.quad, this.pose});
  final List<CornerPair>? quad;
  final SettledCameraPose? pose;
  @override
  CameraLive build() => (pose: pose, quad: quad);
}

// A stale settle from before a mid-move pan -- pinned so a test can prove
// the scene cull no longer reads this at all.
class _FixedCameraSettled extends CameraSettledNotifier {
  _FixedCameraSettled({this.quad});
  final List<CornerPair>? quad;
  @override
  CameraSettled build() => (pose: null, quad: quad);
}

// ── Data helpers ──────────────────────────────────────────────────────────────

NearPoint _point(String id, {PostType postType = PostType.textOnly}) =>
    NearPoint(
      id: id,
      lat: 51.5,
      lng: -0.1,
      score: 0,
      publishedAt: DateTime.utc(2026, 1, 1),
      visibility: Visibility.public,
      isFriend: false,
      isOwn: false,
      postType: postType,
    );

MarkerCluster _cluster(
  String id, {
  ({double lat, double lng}) centroid = const (lat: 51.5, lng: -0.1),
  PostType postType = PostType.textOnly,
}) => MarkerCluster(
  leader: _point(id, postType: postType),
  count: 1,
  radiusMetres: 100,
  spread: 0,
  memberIds: [id],
  hull: const [],
  centroid: centroid,
);

// Explicit fixture — no H3 FFI needed.
final _kFixtureBoundary = Float64List.fromList(const [
  51.6,
  -0.1,
  51.55,
  -0.02,
  51.45,
  -0.02,
  51.4,
  -0.1,
  51.45,
  -0.18,
  51.55,
  -0.18,
]);

FarCell _farCell(String id, {double lat = 51.5, double lng = -0.1}) => FarCell(
  cellId: id,
  pulse: 3,
  patina: 7,
  friendIds: const [],
  lat: lat,
  lng: lng,
  boundary: _kFixtureBoundary,
);

NearPointColumns _nearOne() => NearPointColumns(
  ids: const ['n1'],
  lats: Float64List.fromList([51.5]),
  lngs: Float64List.fromList([-0.1]),
  scores: Int32List.fromList([0]),
  publishedAtTimestamps: Int64List.fromList([0]),
  flags: Uint8List.fromList([0]),
);

CornerPair _cornerFromLatLng(double lat, double lng) => (
  ground: (mx: mercatorXFraction(lng), my: mercatorYFraction(lat)),
  screen: (sx: 0.0, sy: 0.0),
);

// A plain overhead (no bearing, no pitch) view quad over the given lat/lng
// box, in the Z order a settle capture produces (TL, TR, BL, BR).
List<CornerPair> _axisAlignedQuad({
  required double minLat,
  required double maxLat,
  required double minLng,
  required double maxLng,
}) => [
  _cornerFromLatLng(maxLat, minLng),
  _cornerFromLatLng(maxLat, maxLng),
  _cornerFromLatLng(minLat, minLng),
  _cornerFromLatLng(minLat, maxLng),
];

CornerPair _groundCorner(double mx, double my) =>
    (ground: (mx: mx, my: my), screen: (sx: 0.0, sy: 0.0));

({double lat, double lng}) _latLngAt(double mx, double my) => (
  lat: latDegFromMercatorYFraction(my),
  lng: lngDegFromMercatorXFraction(mx),
);

Position _position(double lat, double lng) => Position(
  latitude: lat,
  longitude: lng,
  timestamp: DateTime.now(),
  accuracy: 5,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, _FakeClusters clusters, _FakeMapNotifier map})
_setup() {
  final fakeClusters = _FakeClusters();
  final fakeMap = _FakeMapNotifier();

  final container = ProviderContainer(
    overrides: [
      clustersProvider.overrideWith(() => fakeClusters),
      mapDataProvider.overrideWith(() => fakeMap),
    ],
  );

  addTearDown(container.dispose);
  container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
  container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
  return (container: container, clusters: fakeClusters, map: fakeMap);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('mapSceneProvider', () {
    test('scene contains clusters', () async {
      final (:container, :clusters, map: _) = _setup();

      clusters.set([_cluster('p1'), _cluster('p2')]);
      await pumpEventQueue();

      final scene = container.read(mapSceneProvider);
      expect(scene.clusters, hasLength(2));
    });

    test('cluster update notifies mapSceneProvider', () async {
      final (:container, :clusters, map: _) = _setup();
      container.read(mapSceneProvider);

      var count = 0;
      container.listen(mapSceneProvider, (_, _) => count++);

      clusters.set([_cluster('p1')]);
      await pumpEventQueue();

      expect(count, greaterThan(0));
    });

    group('create-post surface active', () {
      test('placing (no panel) keeps the clusters in the scene', () {
        final (:container, :clusters, map: _) = _setup();
        clusters.set([_cluster('p1')]);
        expect(container.read(mapSceneProvider).clusters, hasLength(1));

        container.read(composeProvider.notifier).beginCreate();

        // The surface fades its content rather than removing it (see
        // MapDirector.contentOpacity) — a scene emptied mid-flight would
        // leave the last markers frozen where the camera left them.
        final scene = container.read(mapSceneProvider);
        expect(scene.clusters, hasLength(1));
      });
    });

    group('far cells', () {
      test('reach the scene unmasked while no sweep origin exists', () {
        final (:container, clusters: _, :map) = _setup();

        map.set(
          MapState.initial().copyWith(
            far: [_farCell('a'), _farCell('b', lat: 51.6)],
          ),
        );

        final scene = container.read(mapSceneProvider);
        expect(scene.far.map((c) => c.cellId), ['a', 'b']);
      });

      test('cells with a centroid inside the readable disc are masked', () {
        final (:container, clusters: _, :map) = _setup();

        // Origin (51.5, -0.1); 'inside' sits on it, 'outside' ~5.5 km north.
        map.set(
          MapState.initial().copyWith(
            near: _nearOne(),
            sweepPosition: _position(51.5, -0.1),
            far: [_farCell('inside'), _farCell('outside', lat: 51.55)],
          ),
        );

        final scene = container.read(mapSceneProvider);
        expect(scene.far.map((c) => c.cellId), ['outside']);
      });

      test('the create-post surface leaves far cells in the scene', () {
        final (:container, clusters: _, :map) = _setup();
        map.set(MapState.initial().copyWith(far: [_farCell('a')]));
        expect(container.read(mapSceneProvider).far, hasLength(1));

        container.read(composeProvider.notifier).beginCreate();

        expect(container.read(mapSceneProvider).far, hasLength(1));
      });
    });
  });

  group('mapSceneProvider — ghostClusters', () {
    ClusterEntry drillEntry(String leaderId) => ClusterEntry(
      leaderId: leaderId,
      memberIds: const ['p1'],
      lat: 51.5,
      lng: -0.1,
      leaderLat: 51.5,
      leaderLng: -0.1,
    );

    test('empty while no drill is active', () {
      final (:container, :clusters, map: _) = _setup();
      clusters.set([_cluster('p1')]);

      expect(container.read(mapSceneProvider).ghostClusters, isEmpty);
    });

    test('shows the top ghost level while a drill is active', () {
      final (:container, :clusters, map: _) = _setup();
      clusters.set([_cluster('p1')]);

      container.read(drillGhostsProvider.notifier).pushLevel([
        _cluster('a'),
        _cluster('b'),
      ], excludingSeedId: 'nope');
      container.read(panelStackProvider.notifier).push(drillEntry('s1'));

      final ids = container
          .read(mapSceneProvider)
          .ghostClusters
          .map((c) => c.leader.id);
      expect(ids, ['a', 'b']);
    });

    test(
      'a stale non-empty ghost stack with no active drill renders nothing',
      () {
        final (:container, :clusters, map: _) = _setup();
        clusters.set([_cluster('p1')]);

        container.read(drillGhostsProvider.notifier).pushLevel([
          _cluster('a'),
        ], excludingSeedId: 'nope');
        // No ClusterEntry pushed — drillScope stays null even though the
        // ghost stack itself is non-empty.

        expect(container.read(mapSceneProvider).ghostClusters, isEmpty);
      },
    );
  });

  group('mapSceneProvider — viewport cull', () {
    const bounds = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);

    test(
      'culls both clusters and ghostClusters to the overridden viewport',
      () {
        final fakeClusters = _FakeClusters();
        final fakeMap = _FakeMapNotifier();
        final container = ProviderContainer(
          overrides: [
            clustersProvider.overrideWith(() => fakeClusters),
            mapDataProvider.overrideWith(() => fakeMap),
            cameraViewportProvider.overrideWith(
              () => _FixedCameraViewport(bounds),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
        container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);

        fakeClusters.set([
          _cluster('in', centroid: const (lat: 5.0, lng: 5.0)),
          _cluster('out', centroid: const (lat: 50.0, lng: 50.0)),
        ]);
        container.read(drillGhostsProvider.notifier).pushLevel([
          _cluster('ghostIn', centroid: const (lat: 5.0, lng: 5.0)),
          _cluster('ghostOut', centroid: const (lat: 50.0, lng: 50.0)),
        ], excludingSeedId: 'nope');
        container
            .read(panelStackProvider.notifier)
            .push(
              ClusterEntry(
                leaderId: 's1',
                memberIds: const ['p1'],
                lat: 51.5,
                lng: -0.1,
                leaderLat: 51.5,
                leaderLng: -0.1,
              ),
            );

        final scene = container.read(mapSceneProvider);
        expect(scene.clusters.map((c) => c.leader.id), ['in']);
        expect(scene.ghostClusters.map((c) => c.leader.id), ['ghostIn']);
      },
    );

    test('every cluster passes through while the viewport is null', () {
      final (:container, :clusters, map: _) = _setup();

      clusters.set([
        _cluster('a', centroid: const (lat: 5.0, lng: 5.0)),
        _cluster('b', centroid: const (lat: 50.0, lng: 50.0)),
      ]);

      final scene = container.read(mapSceneProvider);
      expect(scene.clusters.map((c) => c.leader.id), ['a', 'b']);
    });
  });

  group('mapSceneProvider — quad cull', () {
    test('a cluster in the AABB-but-outside-quad side wedge under a rotated '
        'pose no longer enters the scene', () {
      final fakeClusters = _FakeClusters();
      final fakeMap = _FakeMapNotifier();
      // A diamond stands in for a bearing-rotated camera view: its own
      // bounding box is much larger than the quad itself, so a naive
      // lat/lng box cull would admit ground the camera could never
      // actually see.
      final pairs = [
        _groundCorner(0.5, 0.4), // far
        _groundCorner(0.6, 0.5), // far
        _groundCorner(0.4, 0.5), // near
        _groundCorner(0.5, 0.6), // near
      ];
      // Pinned at max tilt so the far edge stays unpadded, matching the
      // near-only construction this case is about — the far-edge ramp
      // itself is view_quad_test.dart's job.
      const pose = (
        targetLat: 0.0,
        targetLng: 0.0,
        zoom: 10.0,
        bearingDegrees: 0.0,
        tiltDegrees: 60.0,
        viewportWidth: 400.0,
        viewportHeight: 800.0,
        insetTop: 0.0,
        insetBottom: 0.0,
        insetLeft: 0.0,
        insetRight: 0.0,
      );
      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          mapDataProvider.overrideWith(() => fakeMap),
          cameraLiveProvider.overrideWith(
            () => _FixedCameraLive(quad: pairs, pose: pose),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
      container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);

      fakeClusters.set([
        _cluster('centre', centroid: _latLngAt(0.5, 0.5)),
        // Inside the quad's own bounding box (mx, my both in [0.4, 0.6])
        // but outside the diamond, near the untouched far corner —
        // outside the padded quad at max tilt, since the far edge is
        // pinned there.
        _cluster('wedge', centroid: _latLngAt(0.55, 0.42)),
      ]);

      final scene = container.read(mapSceneProvider);
      expect(scene.clusters.map((c) => c.leader.id), ['centre']);
    });

    test('a cluster just behind the near edge, within the backward pad, '
        'does enter the scene', () {
      final fakeClusters = _FakeClusters();
      final fakeMap = _FakeMapNotifier();
      final quad = _axisAlignedQuad(
        minLat: 0,
        maxLat: 10,
        minLng: 0,
        maxLng: 10,
      );
      // The scene's own padded quad's near-edge midpoint — boundary of
      // the pad, so guaranteed admitted there and, since the translation
      // moves it strictly past the raw near edge, guaranteed outside the
      // unpadded quad. Near-edge geometry is tilt-independent, so tilt 0
      // matches mapSceneProvider's own default (no pose override below).
      final padded = paddedCandidacyQuad(
        quadFromCornerPairs(quad),
        factor: kSceneCullQuadPaddingFactor,
        tiltDegrees: 0.0,
        maxTiltDegrees: 60.0,
      );
      final behindNearMid = (
        mx: (padded[2].mx + padded[3].mx) / 2,
        my: (padded[2].my + padded[3].my) / 2,
      );
      final behindNearLatLng = _latLngAt(behindNearMid.mx, behindNearMid.my);

      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          mapDataProvider.overrideWith(() => fakeMap),
          cameraLiveProvider.overrideWith(() => _FixedCameraLive(quad: quad)),
          // Generous enough that the AABB broad-phase doesn't bite —
          // isolates the padded-quad refine as the thing under test.
          cameraViewportProvider.overrideWith(
            () => _FixedCameraViewport((
              minLat: -50.0,
              maxLat: 50.0,
              minLng: -50.0,
              maxLng: 50.0,
            )),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
      container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);

      fakeClusters.set([_cluster('behind', centroid: behindNearLatLng)]);

      final scene = container.read(mapSceneProvider);
      expect(scene.clusters.map((c) => c.leader.id), ['behind']);
    });
  });

  group('mapSceneProvider — quad cull tracks the live camera', () {
    test('a mid-move live quad over a new area admits a cluster there, with '
        'the last settle still pointing at the old area', () {
      final fakeClusters = _FakeClusters();
      final fakeMap = _FakeMapNotifier();
      final staleQuad = _axisAlignedQuad(
        minLat: 0,
        maxLat: 10,
        minLng: 0,
        maxLng: 10,
      );
      final liveQuad = _axisAlignedQuad(
        minLat: 50,
        maxLat: 60,
        minLng: 50,
        maxLng: 60,
      );
      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          mapDataProvider.overrideWith(() => fakeMap),
          // The camera's last real settle -- pinned to prove the scene
          // cull below no longer refines against it.
          cameraSettledProvider.overrideWith(
            () => _FixedCameraSettled(quad: staleQuad),
          ),
          cameraLiveProvider.overrideWith(
            () => _FixedCameraLive(quad: liveQuad),
          ),
          // Generous enough that the AABB broad-phase doesn't bite --
          // isolates the padded-quad refine as the thing under test.
          cameraViewportProvider.overrideWith(
            () => _FixedCameraViewport((
              minLat: -50.0,
              maxLat: 100.0,
              minLng: -50.0,
              maxLng: 100.0,
            )),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
      container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);

      fakeClusters.set([
        // Dead centre of the stale settle's quad -- would pass a
        // settled-quad refine, but nowhere near the live one.
        _cluster('staleArea', centroid: const (lat: 5.0, lng: 5.0)),
        // Dead centre of the live quad -- the area the camera panned to
        // mid-move, with no settle since.
        _cluster('liveArea', centroid: const (lat: 55.0, lng: 55.0)),
      ]);

      final scene = container.read(mapSceneProvider);
      expect(scene.clusters.map((c) => c.leader.id), ['liveArea']);
    });
  });

  group('mapSceneProvider — preview assembly', () {
    ({
      ProviderContainer container,
      _FakeClusters clusters,
      _FakePreviewSelection selection,
    })
    setupWithImages(Map<String, ui.Image> images) {
      final fakeClusters = _FakeClusters();
      final fakeMap = _FakeMapNotifier();
      final fakeSelection = _FakePreviewSelection();
      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          mapDataProvider.overrideWith(() => fakeMap),
          clusterPreviewSelectionProvider.overrideWith(() => fakeSelection),
          clusterMediaCacheProvider.overrideWith(
            () => _FakeClusterMediaCache(previewImages: images),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
      container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
      container.listen(
        clusterPreviewSelectionProvider,
        (_, _) {},
        fireImmediately: true,
      );
      return (
        container: container,
        clusters: fakeClusters,
        selection: fakeSelection,
      );
    }

    test('a selected photo cluster whose bytes exist becomes a marker, and '
        'the id-keyed bytes land on the scene', () async {
      final image = await _tinyImage();
      final (:container, :clusters, :selection) = setupWithImages({'a': image});

      final a = _cluster('a', postType: PostType.camera);
      clusters.set([a]);
      selection.set([a]);

      final scene = container.read(mapSceneProvider);
      expect(scene.markers.single.id, 'a');
      expect(scene.markers.single.form, isA<PhotoMarker>());
      expect(scene.photoImages, {'a': image});
    });

    test('a selected photo cluster with no bytes yet still gets its marker, '
        'with no bytes for the card to find', () {
      final (:container, :clusters, :selection) = setupWithImages(const {});

      final a = _cluster('a', postType: PostType.camera);
      clusters.set([a]);
      selection.set([a]);

      final scene = container.read(mapSceneProvider);
      expect(scene.markers.single.id, 'a');
      expect(scene.markers.single.form, isA<PhotoMarker>());
      expect(scene.photoImages.containsKey('a'), isFalse);
    });

    test('a photo cluster holding retained bytes but no selection entry '
        'renders no marker, and its bytes still reach the scene', () async {
      final image = await _tinyImage();
      final (:container, :clusters, :selection) = setupWithImages({'a': image});

      final a = _cluster('a', postType: PostType.camera);
      clusters.set([a]);
      selection.set(const []);

      final scene = container.read(mapSceneProvider);
      expect(scene.markers, isEmpty);
      expect(scene.photoImages, {'a': image});
    });
  });

  group('mapSceneProvider — text markers', () {
    ({
      ProviderContainer container,
      _FakeClusters clusters,
      _FakePreviewSelection selection,
    })
    setupWithPosts(Map<String, Post> posts) {
      final fakeClusters = _FakeClusters();
      final fakeMap = _FakeMapNotifier();
      final fakeSelection = _FakePreviewSelection();
      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          mapDataProvider.overrideWith(() => fakeMap),
          clusterPreviewSelectionProvider.overrideWith(() => fakeSelection),
          clusterMediaCacheProvider.overrideWith(
            () => _FakeClusterMediaCache(snippets: posts),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
      container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
      container.listen(
        clusterPreviewSelectionProvider,
        (_, _) {},
        fireImmediately: true,
      );
      return (
        container: container,
        clusters: fakeClusters,
        selection: fakeSelection,
      );
    }

    test('a selected text-only cluster with no resolved post yet still gets '
        'its marker, with no body for the card to find', () async {
      final (:container, :clusters, :selection) = setupWithPosts(const {});
      final a = _cluster('a', postType: PostType.textOnly);
      clusters.set([a]);
      selection.set([a]);

      final scene = container.read(mapSceneProvider);
      expect(scene.markers.single.id, 'a');
      expect(scene.markers.single.form, isA<TextMarker>());
      expect(scene.cardBodies.containsKey('a'), isFalse);
    });

    test('a selected text-only cluster with a resolved post carries its body '
        'onto the scene', () async {
      final posts = {
        'a': buildPost(
          id: 'a',
          postType: PostType.textOnly,
          body: 'hello world',
        ),
      };
      final (:container, :clusters, :selection) = setupWithPosts(posts);
      final a = _cluster('a', postType: PostType.textOnly);
      clusters.set([a]);
      selection.set([a]);

      final scene = container.read(mapSceneProvider);
      expect(scene.markers.single.form, isA<TextMarker>());
      expect(scene.cardBodies['a'], 'hello world');
    });

    test(
      'a selected photo-form cluster never lands as a text-form marker',
      () async {
        final posts = {
          'a': buildPost(
            id: 'a',
            postType: PostType.camera,
            body: 'hello world',
          ),
        };
        final (:container, :clusters, :selection) = setupWithPosts(posts);
        final a = _cluster('a', postType: PostType.camera);
        clusters.set([a]);
        selection.set([a]);

        final scene = container.read(mapSceneProvider);
        expect(scene.markers.single.form, isA<PhotoMarker>());
      },
    );
  });

  group('mapSceneProvider — sticky leader marker form', () {
    test("a text-seed cluster whose sticky leader is a photo post renders a "
        "PhotoMarker", () async {
      final seedPost = buildPost(id: 'a', postType: PostType.textOnly);
      final stickyPost = buildPost(id: 'a2', postType: PostType.camera);
      final fakeClusters = _FakeClusters();
      final fakeMap = _FakeMapNotifier();
      final fakeSelection = _FakePreviewSelection();
      final fakeSticky = _FakeStickyLeaders();
      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          mapDataProvider.overrideWith(() => fakeMap),
          clusterPreviewSelectionProvider.overrideWith(() => fakeSelection),
          clusterMediaCacheProvider.overrideWith(
            () => _FakeClusterMediaCache(snippets: {'a': seedPost}),
          ),
          focalCoordinatorProvider.overrideWith(() => fakeSticky),
          postsPagedProvider.overrideWith(
            () => _FakePagedPosts([seedPost, stickyPost]),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(postsPagedProvider, (_, _) {});
      await container.read(postsPagedProvider.future);
      // Forces build() on every fake below before any .set() call.
      container.read(focalCoordinatorProvider);
      container.read(clustersProvider);
      container.read(clusterPreviewSelectionProvider);

      final a = _cluster('a', postType: PostType.textOnly);
      fakeClusters.set([a]);
      fakeSelection.set([a]);
      fakeSticky.set({'a': 'a2'});

      final scene = container.read(mapSceneProvider);
      expect(scene.markers.single.form, isA<PhotoMarker>());
    });

    test("a sticky leader's ground dot sits at its own GPS position, not its "
        "cluster seed's -- the connector must anchor to the post actually "
        "shown", () async {
      final seedPost = buildPost(id: 'a', lat: 51.5, lng: -0.1);
      final stickyPost = buildPost(id: 'a2', lat: 51.503, lng: -0.104);
      final fakeClusters = _FakeClusters();
      final fakeMap = _FakeMapNotifier();
      final fakeSelection = _FakePreviewSelection();
      final fakeSticky = _FakeStickyLeaders();
      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          mapDataProvider.overrideWith(() => fakeMap),
          clusterPreviewSelectionProvider.overrideWith(() => fakeSelection),
          clusterMediaCacheProvider.overrideWith(
            () => _FakeClusterMediaCache(snippets: {'a': seedPost}),
          ),
          focalCoordinatorProvider.overrideWith(() => fakeSticky),
          postsPagedProvider.overrideWith(
            () => _FakePagedPosts([seedPost, stickyPost]),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(postsPagedProvider, (_, _) {});
      await container.read(postsPagedProvider.future);
      container.read(focalCoordinatorProvider);
      container.read(clustersProvider);
      container.read(clusterPreviewSelectionProvider);

      final a = _cluster('a');
      fakeClusters.set([a]);
      fakeSelection.set([a]);

      final beforeSticky = container.read(mapSceneProvider).markers.single;
      expect(beforeSticky.leaderLat, seedPost.lat);
      expect(beforeSticky.leaderLng, seedPost.lng);

      fakeSticky.set({'a': 'a2'});

      final afterSticky = container.read(mapSceneProvider).markers.single;
      expect(afterSticky.leaderLat, stickyPost.lat);
      expect(afterSticky.leaderLng, stickyPost.lng);
      expect(afterSticky.centroidLat, a.centroid.lat);
      expect(afterSticky.centroidLng, a.centroid.lng);
    });
  });

  group('mapSceneProvider — settle profiling', () {
    test(
      'records a scene-rebuild sample with cluster counts before and after cull',
      () {
        final original = settleProfiler;
        settleProfiler = SettleProfiler(enabled: true);
        addTearDown(() => settleProfiler = original);

        final (:container, :clusters, map: _) = _setup();
        clusters.set([_cluster('p1'), _cluster('p2')]);

        container.read(mapSceneProvider);

        final sample = settleProfiler.records.single.sceneRebuildSamples.single;
        expect(sample.clustersBeforeCull, 2);
        expect(sample.clustersAfterCull, 2);
      },
    );

    test('records nothing when disabled', () {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: false);
      addTearDown(() => settleProfiler = original);

      final (:container, :clusters, map: _) = _setup();
      clusters.set([_cluster('p1')]);

      container.read(mapSceneProvider);

      expect(settleProfiler.records, isEmpty);
    });
  });

  group('farBeyondDisc', () {
    // Radius pinned explicitly — these tests must not depend on kNearRadius.
    const radius = 500.0;

    test('drops a cell inside the radius, keeps one beyond it', () {
      // At 51.5° a degree of latitude ≈ 111.3 km: +0.0009° ≈ 100 m (inside),
      // +0.0081° ≈ 900 m (outside).
      final result = farBeyondDisc(
        [_farCell('in', lat: 51.5009), _farCell('out', lat: 51.5081)],
        originLat: 51.5,
        originLng: -0.1,
        radiusMetres: radius,
      );
      expect(result.map((c) => c.cellId), ['out']);
    });

    test('longitude distances shrink by cos(lat)', () {
      // At 51.5° a degree of longitude ≈ 69.3 km: +0.005° ≈ 347 m (inside),
      // +0.01° ≈ 693 m (outside). Without the cos(lat) correction both
      // would measure ≥ 500 m and nothing would be masked.
      final result = farBeyondDisc(
        [_farCell('in', lng: -0.095), _farCell('out', lng: -0.09)],
        originLat: 51.5,
        originLng: -0.1,
        radiusMetres: radius,
      );
      expect(result.map((c) => c.cellId), ['out']);
    });
  });
}
