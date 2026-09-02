/// The drill fit's detent policy: a fit always solves against
/// [PanelDetent.medium]'s own insets, never the currently-applied ones, and
/// large never fits at all — only pans (see `drill_focal_camera_test.dart`
/// for the focal-change side of that pan).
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
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/drill_focal_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';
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

class _FakeClustersNotifier extends ClustersNotifier {
  @override
  List<MarkerCluster> build() => const [];
  void set(List<MarkerCluster> v) => state = v;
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

/// A real triangle so `drillFitBounds` (via `shapePushesFor`) has a genuine
/// ring to fit, matching `shapes_plumbing_test.dart`'s own fixture.
const _kTriangleHull = [
  (lat: 51.4995, lng: -0.1505),
  (lat: 51.4995, lng: -0.1495),
  (lat: 51.501, lng: -0.15),
];

const _kFocalCentroid = (lat: 51.501, lng: -0.149);

MarkerCluster _focalCluster() => MarkerCluster(
  leader: _seed('a'),
  count: 2,
  radiusMetres: 100,
  spread: 0,
  memberIds: const ['a', 'a2'],
  hull: _kTriangleHull,
  centroid: _kFocalCentroid,
);

const _kDrill = ClusterEntry(
  leaderId: 'a',
  memberIds: ['a', 'a2'],
  lat: 51.5,
  lng: -0.15,
  leaderLat: 51.5,
  leaderLng: -0.15,
  centroidLat: 51.5,
  centroidLng: -0.15,
  extentMetres: 90,
);

/// A real four-corner box so the viewport/view-quad cull doesn't collapse
/// the cluster out of the scene — matches `shapes_plumbing_test.dart`.
const _kCornerLngLat = [
  -0.2, 51.4, // (0, 0)
  -0.1, 51.4, // (w, 0)
  -0.2, 51.6, // (0, h)
  -0.1, 51.6, // (w, h)
];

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
      locationProvider.overrideWith((ref) => Stream.value(_pos(51.5, -0.15))),
      clusterPreviewSelectionProvider.overrideWith(
        () => _FakePreviewSelectionNotifier(),
      ),
      postsPagedApiProvider.overrideWithValue(_EmptyPagedPostsApi()),
      clustersProvider.overrideWith(() => fakeClusters),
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

const _kSettleWait = Duration(milliseconds: kFocalMarkerRestMs + 400);

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  List<RecordedCall> cameraWrites(RecordingMapBindings b) =>
      b.calls.where((c) => c.method == 'mapSetCamera').toList();

  testWidgets(
    'entering large produces no fit (no zoom write) -- only a pan to the '
    "focal cluster's centroid",
    (tester) async {
      final (container, fakeClusters) = await _pumpMapScreen(tester);
      final bindings = RecordingMapBindings(cannedUnprojection: _kCornerLngLat);
      await attachMapPatinaEngine(tester, bindings: bindings);

      final stack = container.read(panelStackProvider.notifier);
      stack.push(_kDrill);
      await tester.pump();
      fakeClusters.set([_focalCluster()]);
      await tester.pumpAndSettle();
      expect(container.read(panelDetentProvider), PanelDetent.medium);

      container.read(focalPostProvider.notifier).publish('a2');
      await tester.pump(_kSettleWait);
      bindings.calls.clear();

      container
          .read(panelDetentRequestProvider.notifier)
          .request(PanelDetent.large);
      await tester.pumpAndSettle();

      expect(container.read(panelDetentProvider), PanelDetent.large);
      final writes = cameraWrites(bindings);
      expect(
        writes.where((c) => c.args['zoom'] != null),
        isEmpty,
        reason: 'large must never fit',
      );
      expect(
        writes.any(
          (c) =>
              c.args['lat'] == _kFocalCentroid.lat &&
              c.args['lng'] == _kFocalCentroid.lng,
        ),
        isTrue,
        reason: 'entering large still pans to the focal cluster',
      );
    },
  );

  testWidgets(
    "a fit triggered while at large solves the same zoom as one triggered "
    "at medium -- both always solve against medium's insets",
    (tester) async {
      final (container, fakeClusters) = await _pumpMapScreen(tester);
      final bindings = RecordingMapBindings(cannedUnprojection: _kCornerLngLat);
      await attachMapPatinaEngine(tester, bindings: bindings);

      final stack = container.read(panelStackProvider.notifier);
      stack.push(_kDrill);
      await tester.pump();
      fakeClusters.set([_focalCluster()]);
      await tester.pumpAndSettle();

      final mediumZoom = cameraWrites(bindings).last.args['zoom'] as double;
      expect(mediumZoom, isNotNull);

      container
          .read(panelDetentRequestProvider.notifier)
          .request(PanelDetent.large);
      await tester.pumpAndSettle();
      bindings.calls.clear();

      // A fresh MarkerCluster instance, identical geometry -- simulates the
      // worker replying again while the sheet now sits at large.
      fakeClusters.set([_focalCluster()]);
      await tester.pump();

      final largeZoom = cameraWrites(bindings).last.args['zoom'] as double;
      expect(largeZoom, mediumZoom);
    },
  );

  testWidgets('entering medium from large re-runs the fit', (tester) async {
    final (container, fakeClusters) = await _pumpMapScreen(tester);
    final bindings = RecordingMapBindings(cannedUnprojection: _kCornerLngLat);
    await attachMapPatinaEngine(tester, bindings: bindings);

    final stack = container.read(panelStackProvider.notifier);
    stack.push(_kDrill);
    await tester.pump();
    fakeClusters.set([_focalCluster()]);
    await tester.pumpAndSettle();

    container
        .read(panelDetentRequestProvider.notifier)
        .request(PanelDetent.large);
    await tester.pumpAndSettle();
    bindings.calls.clear();

    container
        .read(panelDetentRequestProvider.notifier)
        .request(PanelDetent.medium);
    await tester.pumpAndSettle();

    final writes = cameraWrites(bindings);
    expect(
      writes.any((c) => c.args['zoom'] != null),
      isTrue,
      reason: 'entering medium refits',
    );
  });
}
