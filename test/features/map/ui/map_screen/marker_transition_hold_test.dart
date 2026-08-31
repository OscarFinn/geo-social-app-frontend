/// The marker set does not flicker empty while a drill retarget is in flight.
///
/// A scope change flies the camera before the worker returns that scope's own
/// clusters, so for the whole window the scene culls and the preview selection
/// both re-derive against the level being left — and the marker list collapses
/// to nothing. `MapEngineHost` holds the outgoing set across exactly that
/// window; these drive the real screen so the rule is tested where it lives,
/// against the model the overlay is actually handed.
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
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay.dart';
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

/// A drilled cluster's panel loads its members over HTTP; a widget test has no
/// server, so the real call throws before the assertion runs.
class _EmptyPagedPostsApi implements PostsPagedApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => (const <Post>[], const <String, PostStats>{});
}

/// Selection is what decides which clusters get a marker; the real notifier
/// needs a settled camera and a budget run, and this file is about neither.
class _FakePreviewSelectionNotifier extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];

  void setSelection(List<MarkerCluster> next) => state = next;
}

/// Stands in for the worker pipeline. It never runs the real [build], so its
/// inherited [ClustersNotifier.servedDrillScope] stays null throughout —
/// which is precisely a drill whose own clusters have not landed yet.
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

const _kHull = [
  (lat: 51.4991, lng: -0.1514),
  (lat: 51.4991, lng: -0.1486),
  (lat: 51.5009, lng: -0.15),
];

/// Screen-corner ground pairs for the settle's view quad, framing [_kCentroid]
/// with room to spare so the scene's own cull never becomes the reason a
/// marker disappears here.
const _kCorners = [
  -0.1600, 51.4900, //
  -0.1400, 51.4900,
  -0.1600, 51.5100,
  -0.1400, 51.5100,
];

/// Where the fake engine projects every marker — seed then centroid, both
/// comfortably on screen.
const _kProjection = [120.0, 700.0, 195.0, 500.0];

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

ClusterEntry _drillEntry(MarkerCluster cluster) => ClusterEntry(
  leaderId: cluster.leader.id,
  memberIds: cluster.memberIds,
  lat: _kCentroid.lat,
  lng: _kCentroid.lng,
  leaderLat: cluster.leader.lat,
  leaderLng: cluster.leader.lng,
  centroidLat: cluster.centroid.lat,
  centroidLng: cluster.centroid.lng,
  extentMetres: 100,
);

typedef _Harness = ({
  ProviderContainer container,
  _FakeClustersNotifier clusters,
  _FakePreviewSelectionNotifier selection,
});

/// Pumps the screen with a live fake engine and one marker already on it.
Future<_Harness> _pumpMapScreen(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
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
      cannedProjection: _kProjection,
      cannedUnprojection: _kCorners,
    ),
  );
  await tester.pumpAndSettle();

  final clusters = [_cluster('a')];
  fakeClusters.setClusters(clusters);
  fakeSelection.setSelection(clusters);
  await tester.pumpAndSettle();

  return (
    container: container,
    clusters: fakeClusters,
    selection: fakeSelection,
  );
}

/// The marker ids the overlay is currently being handed — `MapEngineHost`'s
/// own model, which is what the hold governs.
List<String> _overlayMarkerIds(WidgetTester tester) => [
  for (final entry
      in tester.widget<MarkerOverlay>(find.byType(MarkerOverlay)).model.entries)
    entry.id,
];

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('a marker list emptying while a drill scope change is in flight '
      'keeps the outgoing set on screen', (tester) async {
    final harness = await _pumpMapScreen(tester);
    expect(_overlayMarkerIds(tester), ['a']);

    // The director is now on a scope the fake clusters notifier has never
    // answered for -- the retarget window.
    harness.container
        .read(panelStackProvider.notifier)
        .push(_drillEntry(_cluster('a')));
    await tester.pumpAndSettle();

    // The camera fly's own collapse: nothing survives selection any more.
    harness.selection.setSelection(const []);
    await tester.pumpAndSettle();

    expect(_overlayMarkerIds(tester), ['a']);
  });

  testWidgets('the same empty passes straight through once no scope change is '
      'outstanding', (tester) async {
    final harness = await _pumpMapScreen(tester);
    expect(_overlayMarkerIds(tester), ['a']);

    harness.selection.setSelection(const []);
    await tester.pumpAndSettle();

    expect(_overlayMarkerIds(tester), isEmpty);
  });

  testWidgets('a held set is released the moment the drill scope stops being '
      'outstanding', (tester) async {
    final harness = await _pumpMapScreen(tester);

    harness.container
        .read(panelStackProvider.notifier)
        .push(_drillEntry(_cluster('a')));
    await tester.pumpAndSettle();
    harness.selection.setSelection(const []);
    await tester.pumpAndSettle();
    expect(_overlayMarkerIds(tester), ['a']);

    // Popping puts the director back on the scope the clusters answer for, so
    // the empty is no longer a transition artefact.
    harness.container.read(panelStackProvider.notifier).pop();
    await tester.pumpAndSettle();

    expect(_overlayMarkerIds(tester), isEmpty);
  });

  testWidgets('a non-empty marker list is never held, transition or not', (
    tester,
  ) async {
    final harness = await _pumpMapScreen(tester);

    harness.container
        .read(panelStackProvider.notifier)
        .push(_drillEntry(_cluster('a')));
    await tester.pumpAndSettle();

    final replacement = [_cluster('b')];
    harness.clusters.setClusters(replacement);
    harness.selection.setSelection(replacement);
    await tester.pumpAndSettle();

    expect(_overlayMarkerIds(tester), ['b']);
  });
}
