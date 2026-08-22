/// End-to-end proof that `MapScreen`'s `ref.listen(mapSceneProvider)` site
/// really pushes through to the engine: `clustersProvider` is faked so a
/// cluster can be injected without the real fetch/worker pipeline, and
/// `RecordingMapBindings` (the same seam `camera_plumbing_test.dart` uses)
/// records what actually crossed `MapPatinaState.setHulls`/`setHullStyles`.
/// Fine-grained coverage of the mapping itself (ring flattening, style
/// indices, dedupe semantics) lives in `hulls_binding_test.dart`, off the
/// widget tree — this file only proves the wiring, not the mapping.
library;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:map_patina/map_patina.dart';
import 'package:map_patina/testing.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';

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

class _FakePreviewSelectionNotifier extends PreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
}

/// A directly-settable stand-in for [ClustersNotifier] — skips the real
/// fetch/greedy-cluster worker pipeline entirely, so a test can hand
/// `mapSceneProvider` an exact [MarkerCluster] list and observe what
/// `HullsBinding` does with it.
class _FakeClustersNotifier extends ClustersNotifier {
  @override
  List<MarkerCluster> build() => const [];

  void setClusters(List<MarkerCluster> next) => state = next;
}

NearPoint _seed(String id) => NearPoint(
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

const _kTriangleHull = [
  (lat: 51.4995, lng: -0.1505),
  (lat: 51.4995, lng: -0.1495),
  (lat: 51.501, lng: -0.15),
];

/// A real four-corner box (matching `camera_plumbing_test.dart`'s own
/// fixture) for [RecordingMapBindings.unprojectPoints] to answer with. A
/// plain [RecordingMapBindings]' every `mapRender` call reports "settled"
/// (status 0) immediately, so an unscripted attach still fires a real
/// settle — one whose default `cannedUnprojection` ([0,0] repeated for all
/// four corners) collapses the viewport/view-quad cull to a degenerate box
/// at the origin, silently culling every cluster out of the scene before it
/// ever reaches [HullsBinding]. Supplying a real box keeps the cull a no-op
/// for a cluster centred well inside it.
const _kCornerLngLat = [
  -0.2, 51.4, // (0, 0)
  -0.1, 51.4, // (w, 0)
  -0.2, 51.6, // (0, h)
  -0.1, 51.6, // (w, h)
];

/// Multi-member by default: only a cluster of two or more pushes a hull at
/// all, so a single-member default would give every test here nothing to
/// observe.
MarkerCluster _cluster(
  String id, {
  int count = 3,
  List<({double lat, double lng})> hull = const [],
}) => MarkerCluster(
  seed: _seed(id),
  count: count,
  radiusMetres: 100,
  spread: 0,
  memberIds: [id, for (var i = 1; i < count; i++) '$id-$i'],
  hull: hull,
  centroid: const (lat: 51.5, lng: -0.15),
);

Future<_FakeClustersNotifier> _pumpMapScreen(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final fakeClusters = _FakeClustersNotifier();
  final container = ProviderContainer(
    overrides: [
      mapApiProvider.overrideWithValue(_NullMapApi()),
      healthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
      ),
      locationProvider.overrideWith((ref) => const Stream<Position>.empty()),
      previewSelectionProvider.overrideWith(() => _FakePreviewSelectionNotifier()),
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

  return fakeClusters;
}

/// A [RecordingMapBindings] whose settle reports the real four-corner box
/// above (see [_kCornerLngLat]'s doc), rather than the default degenerate
/// origin — every test in this file needs a real settle for its cluster to
/// survive `mapSceneProvider`'s viewport/view-quad cull.
RecordingMapBindings _settledBindings() =>
    RecordingMapBindings(cannedUnprojection: _kCornerLngLat);

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  List<RecordedCall> hullCalls(RecordingMapBindings b) =>
      b.calls.where((c) => c.method == 'mapSetHulls').toList();
  List<RecordedCall> styleCalls(RecordingMapBindings b) =>
      b.calls.where((c) => c.method == 'mapSetHullStyles').toList();

  testWidgets(
    'a live cluster reaching the scene pushes setHullStyles once and '
    'setHulls with the matching hull',
    (tester) async {
      final fakeClusters = await _pumpMapScreen(tester);
      final bindings = _settledBindings();
      await attachMapPatinaEngine(tester, bindings: bindings);

      fakeClusters.setClusters([_cluster('a', hull: _kTriangleHull)]);
      await tester.pump();

      expect(styleCalls(bindings), hasLength(1));
      final styles = styleCalls(bindings).single.args['styles'] as List<HullStyle>;
      expect(styles, hasLength(2));

      expect(hullCalls(bindings), hasLength(1));
      final hulls = hullCalls(bindings).single.args['hulls'] as List<Hull>;
      expect(hulls, hasLength(1));
      expect(hulls.single.style, 0);
    },
  );

  testWidgets(
    're-settling on an unchanged cluster list pushes neither call again',
    (tester) async {
      final fakeClusters = await _pumpMapScreen(tester);
      final bindings = _settledBindings();
      await attachMapPatinaEngine(tester, bindings: bindings);

      final clusters = [_cluster('a', hull: _kTriangleHull)];
      fakeClusters.setClusters(clusters);
      await tester.pump();
      final hullPushesAfterFirst = hullCalls(bindings).length;
      final stylePushesAfterFirst = styleCalls(bindings).length;

      // Same content, freshly listed — Riverpod's Notifier.state setter
      // still notifies on a new List instance even when its elements are
      // unchanged, so this genuinely exercises the binding's own dedupe
      // rather than Riverpod short-circuiting the rebuild for it.
      fakeClusters.setClusters([_cluster('a', hull: _kTriangleHull)]);
      await tester.pump();

      expect(hullCalls(bindings), hasLength(hullPushesAfterFirst));
      expect(styleCalls(bindings), hasLength(stylePushesAfterFirst));
    },
  );

  testWidgets('a cluster set change pushes a fresh setHulls call', (
    tester,
  ) async {
    final fakeClusters = await _pumpMapScreen(tester);
    final bindings = _settledBindings();
    await attachMapPatinaEngine(tester, bindings: bindings);

    fakeClusters.setClusters([_cluster('a', hull: _kTriangleHull)]);
    await tester.pump();
    final firstCount = hullCalls(bindings).length;

    fakeClusters.setClusters([_cluster('a', hull: _kTriangleHull, count: 99)]);
    await tester.pump();

    expect(hullCalls(bindings).length, greaterThan(firstCount));
  });
}
