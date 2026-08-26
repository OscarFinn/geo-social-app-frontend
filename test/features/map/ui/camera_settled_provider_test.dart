/// Pins `cameraSettledProvider`'s update cadence against a real `MapScreen`
/// host tree: a camera move must never publish a pose, and a camera settle
/// must publish exactly the settled pose's own fields, pose and quad
/// together in one notification.
///
/// Driven through the `map_patina` testing seam (`pump_map_patina.dart`):
/// `MapScreen` mounts `MapPatina`, so a real engine attaches via
/// `MapBindings`. [_ScriptedMapBindings] scripts `map_render`'s per-tick
/// status so the test can drive an explicit active ("moving") tick before a
/// settled one — `RecordingMapBindings` alone always reports status 0
/// ("settled"), which would fire a settle on every tick and could never
/// exercise the move-only assertion.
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
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/location_current_fn_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/camera_settled_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';

import '../../../support/pump_map_patina.dart';

/// Mirrors `connector_publish_triggers_test.dart`'s own null map API — these
/// tests don't care about fetched near/far content.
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

class FakePreviewSelectionNotifier extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
}

/// Scripts `map_render`'s per-call status and pose so a test can drive the
/// engine through an explicit active→settled sequence. Each [queueTick] entry
/// is consumed by one `map_render` call (via the widget's frame ticker); the
/// last entry repeats once the queue runs out. Everything else — pose reads,
/// projections, setters — stays [RecordingMapBindings]'s plain recording
/// behaviour.
class _ScriptedMapBindings extends RecordingMapBindings {
  final List<({int status, MapPose pose})> _script = [];
  int _index = 0;

  void queueTick(int status, MapPose pose) =>
      _script.add((status: status, pose: pose));

  @override
  int mapRender(int engine) {
    super.mapRender(engine); // still records the call like the base class
    if (_script.isEmpty) return MapStatus.ok;
    final entry = _script[_index];
    if (_index < _script.length - 1) _index++;
    cannedPose = entry.pose;
    return entry.status;
  }
}

Future<ProviderContainer> _pumpMapScreen(WidgetTester tester) async {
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
        () => FakePreviewSelectionNotifier(),
      ),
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

  return container;
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('settled camera pose through the real screen', () {
    testWidgets('a camera move does not publish a settled pose', (
      tester,
    ) async {
      final container = await _pumpMapScreen(tester);
      final beforeMove = container.read(cameraSettledProvider).pose;
      expect(beforeMove, isNull, reason: 'nothing has settled yet');

      final bindings = _ScriptedMapBindings()
        ..queueTick(
          1, // active — a gesture in flight, no settle
          const MapPose(lng: 34, lat: 12, zoom: 14, bearing: 90, pitch: 30),
        );
      // Consumes the queued active tick — a real settle edge requires a
      // prior active tick to transition away from, so this also pins that a
      // move alone (never followed by an idle tick) can't be mistaken for one.
      await attachMapPatinaEngine(tester, bindings: bindings);

      expect(container.read(cameraSettledProvider).pose, beforeMove);
    });

    testWidgets(
      'a camera settle publishes the settled pose, viewport size and insets, '
      'quad included, in one notification',
      (tester) async {
        final container = await _pumpMapScreen(tester);
        var notifications = 0;
        container.listen(cameraSettledProvider, (_, _) => notifications++);
        final bindings = _ScriptedMapBindings()
          ..queueTick(
            1, // active tick first — the settle below must be the edge,
            // not just "any tick with a pose".
            const MapPose(lng: 1, lat: 1, zoom: 15, bearing: 0, pitch: 0),
          )
          ..queueTick(
            0, // settled
            const MapPose(
              lng: 34.25,
              lat: 12.5,
              zoom: 14.5,
              bearing: 90.0,
              pitch: 30.0,
            ),
          );
        await attachMapPatinaEngine(tester, bindings: bindings);
        // Consumes the second (settled) queued tick.
        await tester.pump();

        final settled = container.read(cameraSettledProvider);
        final published = settled.pose;
        expect(published, isNotNull);
        expect(published!.targetLat, 12.5);
        expect(published.targetLng, 34.25);
        expect(published.zoom, 14.5);
        expect(published.bearingDegrees, 90.0);
        expect(published.tiltDegrees, 30.0);
        expect(published.viewportWidth, 390.0);
        expect(published.viewportHeight, 844.0);
        // No panel is open in this test, so content insets stay at their
        // startup default.
        expect(published.insetTop, 0.0);
        expect(published.insetBottom, 0.0);
        expect(published.insetLeft, 0.0);
        expect(published.insetRight, 0.0);
        // pose and quad are written in one combined update -- see
        // CameraSettledNotifier.update.
        expect(settled.quad, isNotNull);
        expect(notifications, 1);
      },
    );
  });
}
