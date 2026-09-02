/// End-to-end proof that `MapScreen`'s far-cell watch really pushes through
/// to the engine: `mapDataProvider` is faked so far cells can be injected
/// without the real fetch pipeline, and `RecordingMapBindings` (the same seam
/// `shapes_plumbing_test.dart` uses) records what actually crossed
/// `MapPatinaState.setPatinaCells`. Coverage of the mapping itself (pair-order
/// swap, strength passthrough) lives in `patina_cells_test.dart`, off the
/// widget tree — this file only proves the wiring.
library;

import 'dart:typed_data';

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
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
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

class _FakePreviewSelectionNotifier extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
}

/// A directly-settable stand-in for [MapNotifier] — skips the real sweep
/// pipeline entirely, so a test can hand the screen an exact far-cell list
/// and observe what reaches the engine.
class _FakeMapNotifier extends MapNotifier {
  _FakeMapNotifier(this._initialFar);

  final List<FarCell> _initialFar;

  @override
  MapState build() => MapState.initial().copyWith(far: _initialFar);

  void setFar(List<FarCell> next) => state = state.copyWith(far: next);
}

// Flat lat,lng pairs — a hexagon's worth, matching FarCell.boundary's own
// convention.
final _kBoundary = Float64List.fromList([
  51.1, -0.11, //
  51.2, -0.22,
  51.3, -0.33,
  51.4, -0.44,
  51.5, -0.55,
  51.6, -0.66,
]);

FarCell _farCell(String cellId, {int patina = 40}) => FarCell(
  cellId: cellId,
  pulse: 0,
  patina: patina,
  friendIds: const [],
  lat: 51.35,
  lng: -0.385,
  boundary: _kBoundary,
);

Future<_FakeMapNotifier> _pumpMapScreen(
  WidgetTester tester, {
  List<FarCell> far = const [],
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final fakeMapData = _FakeMapNotifier(far);
  final container = ProviderContainer(
    overrides: [
      mapApiProvider.overrideWithValue(_NullMapApi()),
      networkHealthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
      ),
      locationProvider.overrideWith((ref) => const Stream<Position>.empty()),
      clusterPreviewSelectionProvider.overrideWith(
        () => _FakePreviewSelectionNotifier(),
      ),
      mapDataProvider.overrideWith(() => fakeMapData),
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

  return fakeMapData;
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  List<RecordedCall> patinaCalls(RecordingMapBindings b) =>
      b.calls.where((c) => c.method == 'mapSetPatinaCells').toList();

  List<PatinaCell> lastCells(RecordingMapBindings b) =>
      patinaCalls(b).last.args['cells'] as List<PatinaCell>;

  testWidgets(
    'far cells already in state when the engine attaches still reach it',
    (tester) async {
      await _pumpMapScreen(tester, far: [_farCell('a', patina: 40)]);
      final bindings = RecordingMapBindings();
      await attachMapPatinaEngine(tester, bindings: bindings);

      expect(patinaCalls(bindings), isNotEmpty);
      final cells = lastCells(bindings);
      expect(cells, hasLength(1));
      expect(cells.single.strength, 40);
      expect(cells.single.ring.first, -0.11, reason: 'lng leads the pair');
    },
  );

  testWidgets('a far-cell replacement after attach pushes the new cells', (
    tester,
  ) async {
    final fakeMapData = await _pumpMapScreen(tester);
    final bindings = RecordingMapBindings();
    await attachMapPatinaEngine(tester, bindings: bindings);

    fakeMapData.setFar([_farCell('a', patina: 12), _farCell('b', patina: 200)]);
    await tester.pump();

    expect(lastCells(bindings).map((c) => c.strength), [12, 200]);
  });

  testWidgets('far cells clearing to empty pushes an empty list', (
    tester,
  ) async {
    final fakeMapData = await _pumpMapScreen(tester, far: [_farCell('a')]);
    final bindings = RecordingMapBindings();
    await attachMapPatinaEngine(tester, bindings: bindings);

    fakeMapData.setFar(const []);
    await tester.pump();

    expect(lastCells(bindings), isEmpty);
  });
}
