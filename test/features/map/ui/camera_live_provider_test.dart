/// Pins the live-camera gate `map_camera_driver.dart` writes
/// `cameraLiveProvider` through: a mid-move tick publishes only once the
/// engine's view quad has escaped [kLiveCameraMarginFraction] around the one
/// selection last ran against, a settle publishes whatever the quad did, and
/// a camera holding still publishes nothing however long the engine keeps
/// ticking.
///
/// Driven through the same `map_patina` testing seam as
/// `camera_settled_provider_test.dart` — see that file's doc comment for why
/// a scripted binding, not plain [RecordingMapBindings], is needed to produce
/// a "moving" tick. [_ScriptedMapBindings] here scripts the view quad
/// alongside the pose, since the quad is what the gate measures.
///
/// Every quad fixture is derived from [kLiveCameraMarginFraction] itself, so
/// retuning the margin retunes these cases rather than breaking them.
///
/// `_pumpMapScreen` pins the publish-interval floor to zero by default, so
/// these cases test the margin gate alone regardless of the floor's own
/// current tuning; one case injects a nonzero floor to cover that gate too.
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
import 'package:geo_social/core/engines/mercator.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/camera_live_provider.dart';
import 'package:geo_social/features/map/camera_settled_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/location_current_fn_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_camera_driver.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';

import '../../../support/pump_map_patina.dart';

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

/// Scripts `map_render`'s per-call status together with the pose and view quad
/// the engine answers with for that tick. The last entry repeats once the
/// queue runs out, which is how a "camera holding still" run is driven.
class _ScriptedMapBindings extends RecordingMapBindings {
  _ScriptedMapBindings({super.cannedUnprojection});

  final List<({int status, MapPose pose, MapViewQuad quad})> _script = [];
  int _index = 0;

  void queueTick(int status, MapPose pose, MapViewQuad quad) =>
      _script.add((status: status, pose: pose, quad: quad));

  int get viewReads => calls.where((c) => c.method == 'mapGetView').length;

  @override
  int mapRender(int engine) {
    super.mapRender(engine);
    if (_script.isEmpty) return MapStatus.ok;
    final entry = _script[_index];
    if (_index < _script.length - 1) _index++;
    cannedPose = entry.pose;
    cannedViewQuad = entry.quad;
    return entry.status;
  }
}

/// Degrees the fixture quad spans on both axes — small enough to stay a
/// plausible viewport footprint, and the unit every shift below is a fraction
/// of.
const _kQuadSpanDeg = 0.02;
const _kOriginLat = 51.5;
const _kOriginLng = -0.12;

/// The fixture quad translated east by [spans] of its own width. The gate
/// pads the last-published quad's box by [kLiveCameraMarginFraction] of that
/// span on each side, so `spans` strictly inside that fraction is contained
/// and anything past it escapes.
MapViewQuad _quadShiftedBy(double spans) {
  final minLng = _kOriginLng + spans * _kQuadSpanDeg;
  final maxLng = minLng + _kQuadSpanDeg;
  const minLat = _kOriginLat;
  const maxLat = _kOriginLat + _kQuadSpanDeg;
  return MapViewQuad(
    topLeftLng: minLng,
    topLeftLat: maxLat,
    topRightLng: maxLng,
    topRightLat: maxLat,
    bottomLeftLng: minLng,
    bottomLeftLat: minLat,
    bottomRightLng: maxLng,
    bottomRightLat: minLat,
  );
}

/// A pose distinct per [step] — the engine only fires a pose tick when the
/// pose itself changes, so every scripted move needs one even where the case
/// is about the quad alone.
MapPose _poseAt(int step) => MapPose(
  lng: _kOriginLng + step * 0.001,
  lat: _kOriginLat,
  zoom: 16,
  bearing: 0,
  pitch: 0,
);

/// Four distinct corners for `unprojectPoints`, so a settle's own capture
/// isn't the degenerate single point [RecordingMapBindings] defaults to.
const _kSettleCorners = [-0.2, 51.4, -0.1, 51.4, -0.2, 51.6, -0.1, 51.6];

/// [liveCameraMinPublishInterval] defaults to zero, matching the value these
/// tests were written against -- the driver's own Stopwatch runs on real
/// time, and a synchronous pump can't be relied on to clear a nonzero floor,
/// so a case that isn't testing the floor itself must pin it out.
Future<ProviderContainer> _pumpMapScreen(
  WidgetTester tester, {
  Duration liveCameraMinPublishInterval = Duration.zero,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      mapApiProvider.overrideWithValue(_NullMapApi()),
      networkHealthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
      ),
      locationCurrentFnProvider.overrideWithValue(() async => _pos(0, 0)),
      locationProvider.overrideWith((ref) => const Stream<Position>.empty()),
      clusterPreviewSelectionProvider.overrideWith(
        () => _FakePreviewSelectionNotifier(),
      ),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: MapScreen(
          cacheDirResolver: () async => 'test-cache-dir',
          liveCameraMinPublishInterval: liveCameraMinPublishInterval,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  return container;
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('live camera gate', () {
    testWidgets('the first moving tick publishes pose and quad, with no '
        'settle anywhere', (tester) async {
      final container = await _pumpMapScreen(tester);
      expect(container.read(cameraLiveProvider).pose, isNull);

      final bindings = _ScriptedMapBindings()
        ..queueTick(1, _poseAt(0), _quadShiftedBy(0));
      await attachMapPatinaEngine(tester, bindings: bindings);

      final live = container.read(cameraLiveProvider);
      expect(live.pose, isNotNull);
      expect(live.pose!.targetLng, _poseAt(0).lng);
      expect(live.pose!.viewportWidth, 390.0);
      expect(live.pose!.viewportHeight, 844.0);
      // Bearing crosses compass-native, exactly as the engine reports it.
      expect(live.pose!.bearingDegrees, _poseAt(0).bearing);

      final quad = live.quad;
      expect(quad, isNotNull);
      expect(quad!.length, 4);
      final expected = _quadShiftedBy(0);
      expect(
        quad[0].ground.mx,
        closeTo(mercatorXFraction(expected.topLeftLng), 1e-12),
      );
      expect(
        quad[0].ground.my,
        closeTo(mercatorYFraction(expected.topLeftLat), 1e-12),
      );
      expect(quad[0].screen, (sx: 0.0, sy: 0.0));
      expect(quad[3].screen, (sx: 390.0, sy: 844.0));

      // The settle channel is untouched by a move — this gate is the only new
      // publisher on the path.
      expect(container.read(cameraSettledProvider).pose, isNull);
    });

    testWidgets('a move that stays inside the margin publishes nothing', (
      tester,
    ) async {
      final container = await _pumpMapScreen(tester);
      var publishes = 0;
      container.listen(cameraLiveProvider, (_, _) => publishes++);

      final bindings = _ScriptedMapBindings()
        ..queueTick(1, _poseAt(0), _quadShiftedBy(0))
        ..queueTick(
          1,
          _poseAt(1),
          _quadShiftedBy(kLiveCameraMarginFraction / 2),
        );
      await attachMapPatinaEngine(tester, bindings: bindings);
      expect(
        publishes,
        1,
        reason: 'the first tick has nothing to gate against',
      );

      await tester.pump(); // consumes the inside-margin tick
      expect(publishes, 1);
    });

    testWidgets('a move that escapes the margin publishes', (tester) async {
      final container = await _pumpMapScreen(tester);
      var publishes = 0;
      container.listen(cameraLiveProvider, (_, _) => publishes++);

      final bindings = _ScriptedMapBindings()
        ..queueTick(1, _poseAt(0), _quadShiftedBy(0))
        ..queueTick(
          1,
          _poseAt(1),
          _quadShiftedBy(kLiveCameraMarginFraction * 2),
        );
      await attachMapPatinaEngine(tester, bindings: bindings);
      expect(publishes, 1);

      await tester.pump(); // consumes the escaping tick
      expect(publishes, 2);

      final quad = container.read(cameraLiveProvider).quad!;
      final expected = _quadShiftedBy(kLiveCameraMarginFraction * 2);
      expect(
        quad[0].ground.mx,
        closeTo(mercatorXFraction(expected.topLeftLng), 1e-12),
      );
    });

    testWidgets(
      'a nonzero publish-interval floor suppresses a second escaping-margin '
      'publish that follows right behind the first',
      (tester) async {
        // Long enough that two synchronous ticks in this test can never
        // genuinely span it -- the point is the floor gate firing at all,
        // not real waiting.
        const floor = Duration(seconds: 10);
        final container = await _pumpMapScreen(
          tester,
          liveCameraMinPublishInterval: floor,
        );
        var publishes = 0;
        container.listen(cameraLiveProvider, (_, _) => publishes++);

        final bindings = _ScriptedMapBindings()
          ..queueTick(1, _poseAt(0), _quadShiftedBy(0))
          ..queueTick(
            1,
            _poseAt(1),
            _quadShiftedBy(kLiveCameraMarginFraction * 2),
          );
        await attachMapPatinaEngine(tester, bindings: bindings);
        expect(publishes, 1);

        await tester.pump(); // consumes the escaping tick
        expect(
          publishes,
          1,
          reason:
              'the floor holds the second publish back even though the '
              'pan escaped the margin',
        );
      },
    );

    testWidgets('a settle publishes even though the quad never escaped', (
      tester,
    ) async {
      final container = await _pumpMapScreen(tester);
      var publishes = 0;
      container.listen(cameraLiveProvider, (_, _) => publishes++);

      final bindings = _ScriptedMapBindings(cannedUnprojection: _kSettleCorners)
        ..queueTick(1, _poseAt(0), _quadShiftedBy(0))
        // Same quad the gate was just re-based on, so nothing here could have
        // escaped the margin — only the settle itself can explain a publish.
        ..queueTick(0, _poseAt(0), _quadShiftedBy(0));
      await attachMapPatinaEngine(tester, bindings: bindings);
      expect(publishes, 1);

      await tester.pump(); // consumes the settled tick
      expect(publishes, 2);
      expect(container.read(cameraSettledProvider).pose, isNotNull);
      // The settle's own exact corners, not the last mid-move quad.
      final quad = container.read(cameraLiveProvider).quad!;
      expect(
        quad[0].ground.mx,
        closeTo(mercatorXFraction(_kSettleCorners[0]), 1e-12),
      );
    });

    testWidgets('a ticking camera that never moves publishes nothing further', (
      tester,
    ) async {
      final container = await _pumpMapScreen(tester);
      var publishes = 0;
      container.listen(cameraLiveProvider, (_, _) => publishes++);

      // One entry only: the script holds it, so every later tick reads back a
      // pose and quad identical to the last — the engine answers those with
      // the very same MapView instance, which the driver's identity check
      // ends on.
      final bindings = _ScriptedMapBindings()
        ..queueTick(1, _poseAt(0), _quadShiftedBy(0));
      await attachMapPatinaEngine(tester, bindings: bindings);
      expect(publishes, 1);

      final readsBefore = bindings.viewReads;
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }

      expect(
        bindings.viewReads,
        greaterThan(readsBefore),
        reason:
            'the engine must still be ticking for the silence to mean '
            'anything',
      );
      expect(publishes, 1);
    });
  });
}
