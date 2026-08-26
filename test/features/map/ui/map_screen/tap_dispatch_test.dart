/// One physical tap must dispatch exactly once.
///
/// `map_screen.dart` has two tap paths — `MapPatina`'s own `onTap` while the
/// map is unlocked, and an outer `GestureDetector` while a panel locks it —
/// and they must never both fire for one gesture. Flutter dispatches raw
/// pointer events to `Listener`s before sweeping the gesture arena, so a
/// dispatch that opens a panel flips `director.locked` in between: a
/// detector-side guard reading that flag at callback time sees the *new*
/// value and dispatches a second time. This file pins the invariant against
/// that whole real sequence rather than a stand-in for it.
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
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';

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

/// The drilled cluster's panel loads its members over HTTP; a widget test
/// has no server, so the real call throws a 400 and fails the test before the
/// assertion runs.
class _EmptyPagedPostsApi implements PostsPagedApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => (const <Post>[], const <String, PostStats>{});
}

class _FakePreviewSelectionNotifier extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
}

/// A [RecordingMapBindings] whose camera actually moves: the first
/// `setCamera` — the drill's own north-up ease — swaps what later
/// unprojections answer, exactly as a real easing camera does. Without this
/// the fake resolves the same ground point twice, the second dispatch is
/// absorbed by `_pushDrillEntry`'s already-on-top guard, and the bug leaves
/// no trace to assert on.
class _MovingCameraBindings extends RecordingMapBindings {
  _MovingCameraBindings({
    required super.cannedUnprojection,
    required this.after,
  });

  /// Ground pair every unprojection answers once the camera has been moved.
  final List<double> after;
  bool _armed = false;
  bool _moved = false;

  /// Start honouring camera moves. Called after mount/settle so startup's own
  /// camera writes don't consume the swap.
  void arm() => _armed = true;

  @override
  int mapSetCamera(
    int engine, {
    double? lng,
    double? lat,
    double? zoom,
    double? bearing,
    double? pitch,
    required double durationS,
  }) {
    if (_armed && !_moved) {
      _moved = true;
      cannedUnprojection = after;
    }
    return super.mapSetCamera(
      engine,
      lng: lng,
      lat: lat,
      zoom: zoom,
      bearing: bearing,
      pitch: pitch,
      durationS: durationS,
    );
  }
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

NearPoint _seed(String id) => NearPoint(
  id: id,
  lat: 51.5,
  lng: -0.15,
  score: 0,
  publishedAt: DateTime.utc(2026, 1, 1),
  visibility: Visibility.public,
  isFriend: false,
  isOwn: false,
  postType: PostType.textOnly,
);

const _kCentroid = (lat: 51.5, lng: -0.15);

/// A fat triangle around [_kCentroid], comfortably clear of the capsule
/// aspect gate so it pushes as a polygon.
const _kHull = [
  (lat: 51.4991, lng: -0.1514),
  (lat: 51.4991, lng: -0.1486),
  (lat: 51.5009, lng: -0.15),
];

/// The settle's four screen-corner ground pairs. `RecordingMapBindings`
/// restarts this buffer on every call, so the tap's own single-point
/// unprojection gets pair 0 — the box is therefore deliberately small and
/// centred on the cluster, putting pair 0 *inside* [_kHull] so one fixture
/// serves both: a quad that survives `mapSceneProvider`'s cull, and a tap
/// that lands on the hull.
const _kCornerLngLat = [
  -0.1505, 51.4996, //
  -0.1495, 51.4996,
  -0.1505, 51.5004,
  -0.1495, 51.5004,
];

MarkerCluster _cluster(String id, {int count = 5}) => MarkerCluster(
  seed: _seed(id),
  count: count,
  radiusMetres: 200,
  spread: 120,
  memberIds: List.generate(count, (i) => '$id-$i'),
  hull: _kHull,
  centroid: _kCentroid,
);

Future<(ProviderContainer, _FakeClustersNotifier)> _pumpMapScreen(
  WidgetTester tester,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final fakeClusters = _FakeClustersNotifier();
  final container = ProviderContainer(
    overrides: [
      mapApiProvider.overrideWithValue(_NullMapApi()),
      networkHealthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
      ),
      // A real fix: _dispatchLiveClusterHit needs one to build a ClusterEntry.
      locationProvider.overrideWith(
        (ref) => Stream.value(_pos(_kCentroid.lat, _kCentroid.lng)),
      ),
      clusterPreviewSelectionProvider.overrideWith(
        () => _FakePreviewSelectionNotifier(),
      ),
      clustersProvider.overrideWith(() => fakeClusters),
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

  return (container, fakeClusters);
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('one tap on a cluster hull pushes exactly one ClusterEntry', (
    tester,
  ) async {
    final (container, fakeClusters) = await _pumpMapScreen(tester);
    final bindings = _MovingCameraBindings(
      cannedUnprojection: _kCornerLngLat,
      // Far outside the hull — where a second dispatch lands once the drill's
      // camera ease has started.
      after: const [-0.30, 51.30],
    );
    await attachMapPatinaEngine(tester, bindings: bindings);

    fakeClusters.setClusters([_cluster('a')]);
    await tester.pumpAndSettle();

    bindings.arm();
    await tester.tapAt(const Offset(195, 400));
    await tester.pumpAndSettle();

    final clusterEntries = container
        .read(panelStackProvider)
        .whereType<ClusterEntry>()
        .toList();
    expect(
      clusterEntries,
      hasLength(1),
      reason:
          'a second dispatch stacks another drill (or a displaced bare-map '
          'hit closes the first) — one gesture must dispatch once',
    );
  });
}
