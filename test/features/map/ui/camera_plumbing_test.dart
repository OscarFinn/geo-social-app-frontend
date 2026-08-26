/// Coverage for the camera plumbing `settled_camera_pose_provider_test.dart`
/// doesn't already pin (that file is scoped to `settledCameraPoseProvider`
/// alone): `camera.dart`'s `_onPoseChanged` (pose → HUD glyphs, cluster bin),
/// `_onSettledPoseChanged`'s viewport-cull/view-quad fan-out, and
/// `_maybeCentreOnUser`'s one-shot centring. Driven through the same
/// `map_patina` testing seam — see that file's doc comment for why a
/// scripted binding, not the plain `RecordingMapBindings`, is needed to
/// produce a real "moving" tick.
library;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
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
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/engines/mercator.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/camera_viewport_provider.dart';
import 'package:geo_social/features/map/cluster_bin_provider.dart';
import 'package:geo_social/features/map/get_current_position_provider.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/camera_control_glyphs.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/map/view_quad_provider.dart';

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

class _FakePreviewSelectionNotifier extends PreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
}

/// Scripts `map_render`'s per-call status and pose — see
/// `settled_camera_pose_provider_test.dart`'s doc comment for why
/// `RecordingMapBindings` alone can't produce a "moving" (non-settled) tick.
class _ScriptedMapBindings extends RecordingMapBindings {
  _ScriptedMapBindings({super.cannedUnprojection});

  final List<({int status, MapPose pose})> _script = [];
  int _index = 0;

  void queueTick(int status, MapPose pose) =>
      _script.add((status: status, pose: pose));

  @override
  int mapRender(int engine) {
    super.mapRender(engine);
    if (_script.isEmpty) return MapStatus.ok;
    final entry = _script[_index];
    if (_index < _script.length - 1) _index++;
    cannedPose = entry.pose;
    return entry.status;
  }
}

Future<ProviderContainer> _pumpMapScreen(
  WidgetTester tester, {
  Stream<Position>? locationStream,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      mapApiProvider.overrideWithValue(_NullMapApi()),
      healthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
      ),
      getCurrentPositionProvider.overrideWithValue(() async => _pos(0, 0)),
      locationProvider.overrideWith(
        (ref) => locationStream ?? const Stream<Position>.empty(),
      ),
      previewSelectionProvider.overrideWith(
        () => _FakePreviewSelectionNotifier(),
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

  group('pose (move) plumbing', () {
    testWidgets('a moving pose updates the HUD glyphs and the cluster bin', (
      tester,
    ) async {
      final container = await _pumpMapScreen(tester);
      final beforeBin = container.read(clusterBinProvider);

      final bindings = _ScriptedMapBindings()
        ..queueTick(
          1, // active — never settles, isolating _onPoseChanged
          const MapPose(lng: 10, lat: 20, zoom: 20, bearing: 135, pitch: 45),
        );
      await attachMapPatinaEngine(tester, bindings: bindings);

      final pitch = tester.widget<PitchGlyph>(find.byType(PitchGlyph));
      final compass = tester.widget<CompassGlyph>(find.byType(CompassGlyph));
      final zoom = tester.widget<ZoomGlyph>(find.byType(ZoomGlyph));
      expect(pitch.tiltDegrees.value, 45);
      expect(compass.bearingDegrees.value, 135);
      expect(zoom.zoom.value, 20);

      // z20 near the equator is a much shorter effective distance than the
      // z14.5 startup default the bin provider seeds itself with — a real
      // bin crossing, not just "some write happened".
      expect(container.read(clusterBinProvider), isNot(beforeBin));
    });
  });

  group('compass hold', () {
    testWidgets(
      // A zero-delta drag isolates the start value: whatever the hold config
      // makes of a real drag, at no movement the emitted value IS the start,
      // so nothing here restates a tunable.
      'given a live pose bearing, when a hold begins and moves nowhere, then '
      'the camera write asks for exactly that bearing',
      (tester) async {
        const poseBearing = 135.0;
        await _pumpMapScreen(tester);
        final bindings = _ScriptedMapBindings()
          ..queueTick(
            1, // active — a pose tick is what gives _bearingHoldStart a value
            const MapPose(
              lng: 0,
              lat: 0,
              zoom: 16,
              bearing: poseBearing,
              pitch: 0,
            ),
          );
        await attachMapPatinaEngine(tester, bindings: bindings);
        bindings.calls.clear();

        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('control-compass'))),
        );
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
        await gesture.moveBy(Offset.zero);
        await tester.pump();
        await gesture.up();
        await tester.pump();

        final write = bindings.calls.lastWhere(
          (c) => c.method == 'mapSetCamera',
        );
        expect(write.args['bearing'], closeTo(poseBearing, 1e-9));
      },
    );
  });

  group('pin placement framing', () {
    testWidgets(
      'the placement overlays stay off screen until the camera settles on '
      'the framing they are drawn against',
      (tester) async {
        final container = await _pumpMapScreen(tester);
        final bindings = _ScriptedMapBindings()
          ..queueTick(
            1, // moving — the camera is still easing to the framing
            const MapPose(lng: 0, lat: 0, zoom: 16, bearing: 30, pitch: 45),
          );
        await attachMapPatinaEngine(tester, bindings: bindings);

        await tester.tap(find.byKey(const Key('fab-create')));
        await tester.pump(); // resolves the location fix, opens the surface

        expect(container.read(createPostProvider).active, isTrue);
        expect(find.byKey(const Key('pin-overlay')), findsNothing);
        expect(find.byKey(const Key('pin-cancel')), findsNothing);

        // The write itself: pitch flattened, zoom fitted, bearing untouched.
        final write = bindings.calls.lastWhere(
          (c) => c.method == 'mapSetCamera',
        );
        expect(write.args['pitch'], 0);
        expect(write.args['bearing'], 30);
        expect(write.args['zoom'], isNot(16));

        bindings.queueTick(
          0, // settled
          const MapPose(lng: 0, lat: 0, zoom: 18, bearing: 30, pitch: 0),
        );
        await tester.pump();
        await tester.pump();

        expect(find.byKey(const Key('pin-overlay')), findsOneWidget);
        expect(find.byKey(const Key('pin-cancel')), findsOneWidget);
      },
    );

    testWidgets(
      'placement zeroes the content insets so the camera centre is the '
      'geometric screen centre the overlay is measured against',
      (tester) async {
        await _pumpMapScreen(tester);
        final bindings = _ScriptedMapBindings()
          ..queueTick(
            1,
            const MapPose(lng: 0, lat: 0, zoom: 16, bearing: 0, pitch: 0),
          );
        await attachMapPatinaEngine(tester, bindings: bindings);
        bindings.calls.clear();

        await tester.tap(find.byKey(const Key('fab-create')));
        await tester.pump();

        final insets = bindings.calls.lastWhere(
          (c) => c.method == 'mapSetInsets',
        );
        expect(insets.args['top'], 0);
        expect(insets.args['bottom'], 0);
        expect(insets.args['left'], 0);
        expect(insets.args['right'], 0);
      },
    );

    testWidgets(
      'cancelling restores every field of the pose placement replaced, pitch '
      'included',
      (tester) async {
        await _pumpMapScreen(tester);
        const before = MapPose(
          lng: 1.5,
          lat: 52.5,
          zoom: 16.25,
          bearing: 30,
          pitch: 45,
        );
        final bindings = _ScriptedMapBindings()..queueTick(1, before);
        await attachMapPatinaEngine(tester, bindings: bindings);

        await tester.tap(find.byKey(const Key('fab-create')));
        await tester.pump();
        bindings.queueTick(0, before); // settle, un-gating the options bar
        await tester.pump();
        await tester.pump();
        bindings.calls.clear();

        await tester.tap(find.byKey(const Key('pin-cancel')));
        await tester.pump();

        final restore = bindings.calls.lastWhere(
          (c) => c.method == 'mapSetCamera',
        );
        expect(restore.args['lng'], before.lng);
        expect(restore.args['lat'], before.lat);
        expect(restore.args['zoom'], before.zoom);
        expect(restore.args['bearing'], before.bearing);
        expect(restore.args['pitch'], before.pitch);
      },
    );
  });

  group('settle fan-out', () {
    // Four distinct corners so the resulting bounds/quad aren't a degenerate
    // single point — RecordingMapBindings' unprojectPoints answers this list
    // verbatim, one pair per queried screen corner (0,0)/(w,0)/(0,h)/(w,h).
    const cornerLngLat = [
      -0.2, 51.4, // (0, 0)
      -0.1, 51.4, // (w, 0)
      -0.2, 51.6, // (0, h)
      -0.1, 51.6, // (w, h)
    ];

    testWidgets('a settle publishes the viewport cull bounds and view quad', (
      tester,
    ) async {
      final container = await _pumpMapScreen(tester);
      expect(container.read(cameraStrictViewportProvider), isNull);
      expect(container.read(viewQuadProvider), isNull);

      final bindings = _ScriptedMapBindings(cannedUnprojection: cornerLngLat)
        ..queueTick(
          1, // active tick first, so the settle below is a real edge
          const MapPose(lng: 0, lat: 0, zoom: 15, bearing: 0, pitch: 0),
        )
        ..queueTick(
          0, // settled
          const MapPose(lng: -0.15, lat: 51.5, zoom: 16, bearing: 0, pitch: 0),
        );
      await attachMapPatinaEngine(tester, bindings: bindings);
      await tester.pump(); // consumes the settled tick

      const expectedStrict = (
        minLat: 51.4,
        maxLat: 51.6,
        minLng: -0.2,
        maxLng: -0.1,
      );
      final strict = container.read(cameraStrictViewportProvider);
      expect(strict, isNotNull);
      expect(strict!.minLat, closeTo(expectedStrict.minLat, 1e-9));
      expect(strict.maxLat, closeTo(expectedStrict.maxLat, 1e-9));
      expect(strict.minLng, closeTo(expectedStrict.minLng, 1e-9));
      expect(strict.maxLng, closeTo(expectedStrict.maxLng, 1e-9));

      final expectedPadded = padBounds(expectedStrict, kCullPadFraction);
      final padded = container.read(cameraViewportProvider);
      expect(padded, isNotNull);
      expect(padded!.minLat, closeTo(expectedPadded.minLat, 1e-9));
      expect(padded.maxLat, closeTo(expectedPadded.maxLat, 1e-9));
      expect(padded.minLng, closeTo(expectedPadded.minLng, 1e-9));
      expect(padded.maxLng, closeTo(expectedPadded.maxLng, 1e-9));

      final pairs = container.read(viewQuadProvider);
      expect(pairs, isNotNull);
      expect(pairs!.length, 4);
      for (var i = 0; i < 4; i++) {
        expect(
          pairs[i].ground.mx,
          closeTo(mercatorXFraction(cornerLngLat[i * 2]), 1e-9),
        );
        expect(
          pairs[i].ground.my,
          closeTo(mercatorYFraction(cornerLngLat[i * 2 + 1]), 1e-9),
        );
      }
      expect(pairs[0].screen, (sx: 0.0, sy: 0.0));
      expect(pairs[3].screen, (sx: 390.0, sy: 844.0));
    });
  });

  group('centre on user', () {
    // Every engine attach writes MapScreen's own initial pose first (an
    // instant write, durationS 0.0) before any centring can happen — filter
    // those out so this group only sees _maybeCentreOnUser's own eased
    // writes (durationS 0.3, from _kCameraEaseDuration).
    List<RecordedCall> centringCalls(RecordingMapBindings bindings) => bindings
        .calls
        .where((c) => c.method == 'mapSetCamera' && c.args['durationS'] != 0.0)
        .toList();

    ({double? lng, double? lat, double? zoom})? firstCentringCall(
      RecordingMapBindings bindings,
    ) {
      final call = centringCalls(bindings).firstOrNull;
      if (call == null) return null;
      return (
        lng: call.args['lng'] as double?,
        lat: call.args['lat'] as double?,
        zoom: call.args['zoom'] as double?,
      );
    }

    testWidgets(
      'a first location fix centres the camera once, at zoom 14; a second '
      'fix does not re-centre',
      (tester) async {
        final locationController = StreamController<Position>();
        addTearDown(locationController.close);
        await _pumpMapScreen(tester, locationStream: locationController.stream);

        final bindings = RecordingMapBindings();
        await attachMapPatinaEngine(tester, bindings: bindings);
        expect(firstCentringCall(bindings), isNull);

        locationController.add(_pos(12.5, 34.5));
        await tester.pump();

        final first = firstCentringCall(bindings);
        expect(first, isNotNull);
        expect(first!.lat, 12.5);
        expect(first.lng, 34.5);
        expect(first.zoom, 14);

        final callsAfterFirstFix = centringCalls(bindings).length;

        locationController.add(_pos(50, 60));
        await tester.pump();

        expect(
          centringCalls(bindings).length,
          callsAfterFirstFix,
          reason: 'a second fix must not fire another setCamera write',
        );
      },
    );

    testWidgets(
      'a fix that arrives before the engine is live centres the camera once '
      'the engine catches up',
      (tester) async {
        final locationController = StreamController<Position>();
        addTearDown(locationController.close);
        await _pumpMapScreen(tester, locationStream: locationController.stream);

        locationController.add(_pos(1, 2));
        await tester.pump();

        final bindings = RecordingMapBindings();
        await attachMapPatinaEngine(tester, bindings: bindings);

        final call = firstCentringCall(bindings);
        expect(call, isNotNull);
        expect(call!.lat, 1);
        expect(call.lng, 2);
        expect(call.zoom, 14);
      },
    );
  });
}
