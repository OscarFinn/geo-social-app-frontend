import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/patina_overlay_provider.dart';
import 'package:geo_social/features/map/patina_pipeline_provider.dart';
import 'package:geo_social/features/map/patina_vector_overlay_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';

import '../../../support/fake_maplibre_platform.dart';

/// Resolves every call immediately with an empty payload — mirrors
/// `map_screen_test.dart`'s own `_NullMapApi`; these tests don't care about
/// fetched near/far content, only about which pipeline `map_screen` wires up.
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
}

/// Counts its own `build` calls instead of running the real compose
/// pipeline — merely building [PatinaOverlayNotifier] reaches the real
/// MapTiler style-palette fetch (see its `build`), so a nonzero count is
/// itself proof that something read or watched `patinaOverlayProvider`.
class _SpyPatinaOverlayNotifier extends PatinaOverlayNotifier {
  int buildCallCount = 0;

  @override
  Map<String, PatinaTileFrame> build() {
    buildCallCount++;
    return {};
  }
}

/// A directly-publishable stand-in for [PatinaVectorOverlayNotifier]: skips
/// the real scheduler/geometry/isolate pipeline (covered end to end by
/// `patina_vector_overlay_provider_test.dart`) so these tests can tell
/// whether `map_screen` forwarded a settle into it.
class _FakeVectorNotifier extends PatinaVectorOverlayNotifier {
  int onCameraIdleCallCount = 0;

  @override
  Map<int, PatinaShardFrame> build() => {};

  @override
  void onCameraIdle(
    CameraPosition pose,
    List<CornerPair> pairs, {
    required ({double lat, double lng}) userLocation,
    double devicePixelRatio = 1.0,
  }) {
    onCameraIdleCallCount++;
  }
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

/// Mounts a real [MapScreen] against [platform] (registered as the
/// `maplibre_gl` platform implementation), with [bitmapNotifier] and
/// [vectorNotifier] pre-built instances substituted for both patina
/// notifiers, and drives it through creation and style-load. By the time
/// this returns, `_controller` is attached and `_styleLoaded` is true,
/// mirroring a real map session at first paint.
Future<ProviderContainer> _pumpReadyMapScreen(
  WidgetTester tester, {
  required FakeMapLibrePlatform platform,
  required PatinaPipeline pipeline,
  required _SpyPatinaOverlayNotifier bitmapNotifier,
  required _FakeVectorNotifier vectorNotifier,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final previousFactory = MapLibrePlatform.createInstance;
  addTearDown(() => MapLibrePlatform.createInstance = previousFactory);
  MapLibrePlatform.createInstance = () => platform;
  platform.triggerPlatformViewCreated = true;

  final container = ProviderContainer(
    overrides: [
      mapApiProvider.overrideWithValue(_NullMapApi()),
      healthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0),
      ),
      getCurrentPositionProvider.overrideWithValue(() async => _pos(0, 0)),
      locationProvider.overrideWith((ref) => const Stream<Position>.empty()),
      patinaPipelineProvider.overrideWithValue(pipeline),
      patinaOverlayProvider.overrideWith(() => bitmapNotifier),
      patinaVectorOverlayProvider.overrideWith(() => vectorNotifier),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: MapScreen()),
    ),
  );
  await tester.pumpAndSettle();

  // Style-loaded is a separate native event from platform-view creation —
  // fire it explicitly, as the real plugin would once the style JSON
  // finishes loading.
  platform.onMapStyleLoadedPlatform.call(null);
  await tester.pumpAndSettle();

  return container;
}

bool _touchesBitmapTile(PlatformCall call) =>
    call.positionalArgs.isNotEmpty &&
    call.positionalArgs.first is String &&
    (call.positionalArgs.first as String).startsWith('patina-tile-');

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });

  group('vector pipeline selected', () {
    testWidgets(
      'a camera settle never builds the bitmap notifier and produces zero '
      'bitmap-pipeline controller operations',
      (tester) async {
        final platform = FakeMapLibrePlatform();
        final bitmapNotifier = _SpyPatinaOverlayNotifier();
        final vectorNotifier = _FakeVectorNotifier();
        await _pumpReadyMapScreen(
          tester,
          platform: platform,
          pipeline: PatinaPipeline.vector,
          bitmapNotifier: bitmapNotifier,
          vectorNotifier: vectorNotifier,
        );
        platform.reset();

        platform.onCameraIdlePlatform.call(
          const CameraPosition(target: LatLng(1, 2), zoom: 15),
        );
        await tester.pumpAndSettle();

        expect(bitmapNotifier.buildCallCount, 0);
        expect(platform.callsFor('addImageSource'), isEmpty);
        expect(platform.callsFor('addRasterLayer'), isEmpty);
        expect(platform.calls.where(_touchesBitmapTile), isEmpty);
      },
    );
  });

  group('off pipeline selected', () {
    testWidgets(
      'a camera settle never builds the bitmap notifier and never forwards '
      'to the vector notifier either',
      (tester) async {
        final platform = FakeMapLibrePlatform();
        final bitmapNotifier = _SpyPatinaOverlayNotifier();
        final vectorNotifier = _FakeVectorNotifier();
        await _pumpReadyMapScreen(
          tester,
          platform: platform,
          pipeline: PatinaPipeline.off,
          bitmapNotifier: bitmapNotifier,
          vectorNotifier: vectorNotifier,
        );
        platform.reset();

        platform.onCameraIdlePlatform.call(
          const CameraPosition(target: LatLng(1, 2), zoom: 15),
        );
        await tester.pumpAndSettle();

        expect(bitmapNotifier.buildCallCount, 0);
        expect(vectorNotifier.onCameraIdleCallCount, 0);
        expect(platform.callsFor('addImageSource'), isEmpty);
        expect(platform.callsFor('addRasterLayer'), isEmpty);
        expect(platform.calls.where(_touchesBitmapTile), isEmpty);
      },
    );
  });

  group('bitmap pipeline selected (default)', () {
    testWidgets('a camera settle builds the bitmap notifier', (tester) async {
      final platform = FakeMapLibrePlatform();
      final bitmapNotifier = _SpyPatinaOverlayNotifier();
      final vectorNotifier = _FakeVectorNotifier();
      await _pumpReadyMapScreen(
        tester,
        platform: platform,
        pipeline: PatinaPipeline.bitmap,
        bitmapNotifier: bitmapNotifier,
        vectorNotifier: vectorNotifier,
      );
      platform.reset();

      platform.onCameraIdlePlatform.call(
        const CameraPosition(target: LatLng(1, 2), zoom: 15),
      );
      await tester.pumpAndSettle();

      // The positive control for the two groups above: proves this harness
      // actually detects a build when map_screen does wire the bitmap
      // notifier up, rather than the "0" assertions passing vacuously.
      expect(bitmapNotifier.buildCallCount, greaterThan(0));
      expect(vectorNotifier.onCameraIdleCallCount, 0);
    });
  });
}
