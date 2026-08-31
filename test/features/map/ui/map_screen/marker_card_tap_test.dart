/// A marker card's frame is a tap target of its own, and it outranks the
/// ground beneath it.
///
/// `map_screen.dart` resolves every tap through one path: card rects first,
/// in reverse paint order, then the hull test, then bare map. These drive the
/// real screen — a mounted engine fake projecting the marker to a known
/// screen point — so what the delegate published and what the resolver tested
/// are the same rects, not a stand-in pair.
library;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:map_patina/testing.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart'
    show TextMarker;
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/drill_focal_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_connector_path.dart'
    show cardFrameSizeFor;
import 'package:geo_social/features/map/ui/map_screen/marker_overlay.dart'
    show kMarkerCardFloatPx;
import 'package:geo_social/features/posts/paged_posts_provider.dart';

import '../../../../support/pump_map_patina.dart';

class _NullMapApi implements MapApi {
  static final _header = MapWireHeader(
    version: 4,
    baseLat: 0,
    baseLng: 0,
    baseTime: 0,
    latScale: 1,
    lngScale: 1,
  );

  @override
  Future<MapResult> getMap({
    required double lat,
    required double lng,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  }) async => MapResult(
    header: _header,
    near: NearPointColumns.empty,
    far: const [],
    payloadBytes: 0,
  );

  @override
  Future<MapDeltaResult> getMapDelta({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  }) async => MapDeltaResult(
    header: _header,
    near: NearPointColumns.empty,
    payloadBytes: 0,
  );

  @override
  Future<MapStatsResult> getMapStats({
    required double lat,
    required double lng,
    required DateTime since,
  }) async => const MapStatsResult(baseTime: 0, payloadBytes: 0);

  @override
  Future<MapDeltaResult> getFriendResync({
    required String userId,
    required double lat,
    required double lng,
  }) async => MapDeltaResult(
    header: _header,
    near: NearPointColumns.empty,
    payloadBytes: 0,
  );
}

/// The drilled cluster's panel loads its members over HTTP; a widget test has
/// no server, so the real call throws before the assertion runs.
class _EmptyPagedPostsApi implements PostsPagedApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => (const <Post>[], const <String, PostStats>{});
}

/// Selection drives which clusters get a marker at all — the real notifier
/// needs a settled camera and a preview budget run, neither of which this
/// test is about.
class _FakePreviewSelectionNotifier extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];

  void setSelection(List<MarkerCluster> next) => state = next;
}

class _FakeClustersNotifier extends ClustersNotifier {
  @override
  List<MarkerCluster> build() => const [];

  void setClusters(List<MarkerCluster> next) => state = next;
}

Position _pos(double lat, double lng) => Position(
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

const _kCentroid = (lat: 51.5, lng: -0.15);

/// A fat triangle around [_kCentroid], comfortably clear of the capsule
/// aspect gate so it pushes as a polygon.
const _kHull = [
  (lat: 51.4991, lng: -0.1514),
  (lat: 51.4991, lng: -0.1486),
  (lat: 51.5009, lng: -0.15),
];

/// Screen-corner ground pairs for the settle's view quad. `RecordingMapBindings`
/// restarts the buffer on every call, so a tap's single-point unprojection
/// answers pair 0 — which is why each fixture below picks pair 0 for what the
/// ground under a tap should resolve to, while all four still frame the
/// cluster so the scene cull keeps it.
const _kCornersOverHull = [
  -0.1505, 51.4996, //
  -0.1495, 51.4996,
  -0.1505, 51.5004,
  -0.1495, 51.5004,
];

/// The same framing widened so pair 0 lands well outside [_kHull]: the ground
/// under every tap is bare map.
const _kCornersOffHull = [
  -0.1600, 51.4900, //
  -0.1400, 51.4900,
  -0.1600, 51.5100,
  -0.1400, 51.5100,
];

NearPoint _seed(String id) => NearPoint(
  id: id,
  lat: _kCentroid.lat,
  lng: _kCentroid.lng,
  score: 0,
  publishedAt: DateTime.utc(2026, 1, 1),
  visibility: Visibility.public,
  isFriend: false,
  isOwn: false,
  postType: PostType.textOnly,
);

MarkerCluster _cluster(String id, {int count = 5}) => MarkerCluster(
  leader: _seed(id),
  count: count,
  radiusMetres: 200,
  spread: 120,
  memberIds: List.generate(count, (i) => '$id-$i'),
  hull: _kHull,
  centroid: _kCentroid,
);

/// A sticky leader: a cluster member that is not its seed, pinned away from
/// the seed so the detail entry's own coordinates prove which post was used.
Post _leaderPost(String id) => Post(
  id: id,
  userId: 'u',
  username: 'u',
  body: 'body',
  lat: _kCentroid.lat + 0.002,
  lng: _kCentroid.lng + 0.002,
  postType: PostType.textOnly,
  visibility: Visibility.public,
  pinnedAt: DateTime.utc(2026, 1, 1),
  isFriend: false,
);

const _kScreen = Size(390, 844);

/// Where the marker's card anchor (its cluster centroid) projects to. Held
/// well inside the canvas so the whole frame lands on screen.
const _kCardAnchor = Offset(195, 500);

/// Where the marker's ground dot projects to — nowhere near the card, so a
/// published rect can only have come from the card anchor above.
const _kSeedAnchor = Offset(120, 700);

/// The rect the card draws at, by the delegate's own placement rule: centred
/// on its anchor and lifted clear of it.
Rect _cardRect() {
  final frame = cardFrameSizeFor(const TextMarker());
  return Rect.fromLTWH(
    _kCardAnchor.dx - frame.width / 2,
    _kCardAnchor.dy - frame.height - kMarkerCardFloatPx,
    frame.width,
    frame.height,
  );
}

/// Pumps the screen, attaches a fake engine, then lands [clusters]. The
/// clusters arrive last on purpose: the overlay only steps forward onto a
/// model once a projection publish carries that model's own points list, and
/// only a marker-set change after the engine exists produces one.
Future<ProviderContainer> _pumpMapScreen(
  WidgetTester tester, {
  required List<MarkerCluster> clusters,
  required List<double> corners,
  Map<String, Post> displayPosts = const {},
}) async {
  tester.view.physicalSize = _kScreen;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final fakeClusters = _FakeClustersNotifier();
  final fakeSelection = _FakePreviewSelectionNotifier();
  final container = ProviderContainer(
    overrides: [
      mapApiProvider.overrideWithValue(_NullMapApi()),
      networkHealthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
      ),
      locationProvider.overrideWith(
        (ref) => Stream.value(_pos(_kCentroid.lat, _kCentroid.lng)),
      ),
      clusterPreviewSelectionProvider.overrideWith(() => fakeSelection),
      clustersProvider.overrideWith(() => fakeClusters),
      clusterDisplayPostsProvider.overrideWithValue(displayPosts),
      postsPagedApiProvider.overrideWithValue(_EmptyPagedPostsApi()),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: MapScreen(cacheDirResolver: () async => 'test-cache-dir'),
      ),
    ),
  );
  await tester.pumpAndSettle();

  await attachMapPatinaEngine(
    tester,
    bindings: RecordingMapBindings(
      // Two points per marker, seed then centroid, in that order.
      cannedProjection: [
        _kSeedAnchor.dx,
        _kSeedAnchor.dy,
        _kCardAnchor.dx,
        _kCardAnchor.dy,
      ],
      cannedUnprojection: corners,
    ),
  );
  await tester.pumpAndSettle();

  fakeClusters.setClusters(clusters);
  fakeSelection.setSelection(clusters);
  await tester.pumpAndSettle();

  return container;
}

/// One tap plus the frames its dispatch needs. Never `pumpAndSettle`: an
/// opened panel's loading spinner animates forever, and the focal-post
/// debounce leaves a timer that has to fire before the tree is torn down.
Future<void> _tap(WidgetTester tester, Offset at) async {
  await tester.tapAt(at);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets(
    'a tap on a card opens the post it previews, with its cluster list '
    'beneath — the leader post, not the cluster seed',
    (tester) async {
      final leader = _leaderPost('a-3');
      final container = await _pumpMapScreen(
        tester,
        clusters: [_cluster('a')],
        corners: _kCornersOverHull,
        displayPosts: {'a': leader},
      );

      await _tap(tester, _cardRect().center);

      final stack = container.read(panelStackProvider);
      expect(stack.whereType<ClusterEntry>().single.leaderId, 'a');
      final detail = stack.whereType<PostDetailEntry>().single;
      expect(detail.postId, leader.id);
      expect(detail.siblingIds, _cluster('a').memberIds);
      expect(detail.lat, leader.lat);
      expect(detail.lng, leader.lng);
      // The cluster list sits underneath, so back lands on it.
      expect(stack.last, isA<PostDetailEntry>());
      expect(stack[stack.length - 2], isA<ClusterEntry>());
    },
  );

  testWidgets(
    'the card wins over the hull it floats above: the same tap resolved '
    'against ground alone opens the list and no post',
    (tester) async {
      final container = await _pumpMapScreen(
        tester,
        clusters: [_cluster('a')],
        corners: _kCornersOverHull,
        displayPosts: {'a': _leaderPost('a-3')},
      );

      // Off the card, but the fake unprojects every tap to the same ground
      // point — inside the hull — so this is the hull's own answer.
      await _tap(tester, _cardRect().center + const Offset(0, 200));

      final stack = container.read(panelStackProvider);
      expect(stack.whereType<ClusterEntry>(), hasLength(1));
      expect(
        stack.whereType<PostDetailEntry>(),
        isEmpty,
        reason: 'a multi-member hull tap opens the list only',
      );
    },
  );

  testWidgets(
    "a card reaching past its hull's ring still hits: the ground under it "
    'is bare map, and the card alone answers',
    (tester) async {
      final leader = _leaderPost('a-3');
      final container = await _pumpMapScreen(
        tester,
        clusters: [_cluster('a')],
        corners: _kCornersOffHull,
        displayPosts: {'a': leader},
      );

      // Bare ground: a tap anywhere but the card resolves to nothing.
      await _tap(tester, _cardRect().center + const Offset(0, 200));
      expect(container.read(panelStackProvider), isEmpty);

      await _tap(tester, _cardRect().center);

      final stack = container.read(panelStackProvider);
      expect(stack.whereType<ClusterEntry>().single.leaderId, 'a');
      expect(stack.whereType<PostDetailEntry>().single.postId, leader.id);
    },
  );

  testWidgets(
    'a single-member cluster answers from its card only — its ground pushes '
    'no hull, so a tap there is bare map',
    (tester) async {
      final container = await _pumpMapScreen(
        tester,
        clusters: [_cluster('a', count: 1)],
        corners: _kCornersOverHull,
      );

      // Off the card, on the ground a multi-member cluster of this exact
      // geometry would answer for: nothing is pushed there to be hit.
      await _tap(tester, _cardRect().center + const Offset(0, 200));
      expect(container.read(panelStackProvider), isEmpty);

      await _tap(tester, _cardRect().center);

      final stack = container.read(panelStackProvider);
      expect(stack.whereType<ClusterEntry>().single.leaderId, 'a');
      // No display post resolved, so the card previews the cluster's own
      // seed and the detail falls back to the seed's pin.
      final detail = stack.whereType<PostDetailEntry>().single;
      expect(detail.postId, 'a');
      expect(detail.lat, _kCentroid.lat);
      expect(detail.lng, _kCentroid.lng);
    },
  );
}
