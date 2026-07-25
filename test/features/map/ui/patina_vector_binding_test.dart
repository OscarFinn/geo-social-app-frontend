import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/cell_bounds.dart';
import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart';
import 'package:geo_social/core/engines/patina_render/patina_layer_style.dart';
import 'package:geo_social/core/engines/patina_render/shard_geojson.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/patina_overlay_provider.dart';
import 'package:geo_social/features/map/patina_pipeline_provider.dart';
import 'package:geo_social/features/map/patina_vector_overlay_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';
import 'package:geo_social/features/map/ui/patina_vector_binding.dart';

import '../../../support/fake_maplibre_platform.dart';

/// Resolves every call immediately with an empty payload — mirrors
/// `map_screen_test.dart`'s own `_NullMapApi`; these tests don't care about
/// fetched near/far content, only about the patina vector wiring.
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

/// No test in this file exercises the bitmap pipeline — off so mounting
/// [MapScreen] never reaches the real MapTiler style-palette fetch (mirrors
/// `map_screen_test.dart`'s own `_PatinaOffNotifier`).
class _PatinaOffNotifier extends PatinaOverlayEnabledNotifier {
  @override
  bool build() => false;
}

/// A directly-publishable stand-in for [PatinaVectorOverlayNotifier]: skips
/// the real scheduler/geometry/isolate pipeline (covered end to end by
/// `patina_vector_overlay_provider_test.dart`) so these tests can assert the
/// map-controller wiring against known-exact [PatinaShardFrame] snapshots,
/// and records every [onCameraIdle]/[onMemoryPressure] forward so the
/// wiring's own call arguments (not the scheduler's reaction to them) can be
/// checked.
class _FakeVectorNotifier extends PatinaVectorOverlayNotifier {
  final onCameraIdleCalls =
      <({List<CornerPair> pairs, ({double lat, double lng}) userLocation})>[];
  int onMemoryPressureCallCount = 0;

  @override
  Map<int, PatinaShardFrame> build() => {};

  @override
  void onCameraIdle(
    CameraPosition pose,
    List<CornerPair> pairs, {
    required ({double lat, double lng}) userLocation,
    double devicePixelRatio = 1.0,
  }) {
    onCameraIdleCalls.add((pairs: pairs, userLocation: userLocation));
  }

  @override
  void onMemoryPressure() => onMemoryPressureCallCount++;

  /// Publishes [next] as the provider's own state — the trigger for
  /// `map_screen`'s `ref.listen(patinaVectorOverlayProvider, ...)`.
  void publish(Map<int, PatinaShardFrame> next) => state = next;
}

/// One real (if trivial) member per shard id — a single cell's own
/// background-undercoat geometry, nothing else — so a test can assert
/// [_addShard]'s `addSource` payload is genuinely [assembleShardGeoJson] run
/// over [PatinaShardFrame.members], not a hardcoded stand-in a test could
/// pass even if the binding stopped assembling at all.
List<ShardMember> _membersFor(int shardId) {
  final boundary = cellBoundaryToMercator(
    Float64List.fromList([
      0.001,
      -0.001,
      0.001,
      0.001,
      -0.001,
      0.001,
      -0.001,
      -0.001,
    ]),
  );
  final geometry = buildCellGeometry(
    cellBoundary: boundary,
    tileZoom: 0,
    tiles: const [],
  );
  return [('cell-$shardId', geometry)];
}

/// A [PatinaShardFrame] fixture carrying one real member — these tests
/// assert the binding's controller-call wiring, not geometry content, but
/// the member must be real enough for [assembleShardGeoJson] to run over it
/// the same way [PatinaVectorBinding] does.
PatinaShardFrame _shardFrame(int shardId, {int paintVersion = 0}) {
  const transparentMatch = <Object>[
    'match',
    ['id'],
    'rgba(0,0,0,0)',
  ];
  return PatinaShardFrame(
    shardId: shardId,
    members: _membersFor(shardId),
    paint: (
      groundFillColor: transparentMatch,
      buildingFillColor: transparentMatch,
      roadLine: (lineColor: transparentMatch, lineWidth: 2.0),
      waterwayLine: (lineColor: transparentMatch, lineWidth: 1.0),
    ),
    paintVersion: paintVersion,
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

/// Mounts a real [MapScreen] against [platform] (registered as the
/// `maplibre_gl` platform implementation) and [vectorNotifier], drives the
/// fake platform view through creation and style-load, and returns the
/// resulting [ProviderContainer]. By the time this returns, `_controller` is
/// attached and `_styleLoaded` is true, mirroring a real map session at
/// first paint.
Future<ProviderContainer> _pumpReadyMapScreen(
  WidgetTester tester, {
  required FakeMapLibrePlatform platform,
  required PatinaPipeline pipeline,
  required _FakeVectorNotifier vectorNotifier,
  ({double lat, double lng})? locationFix,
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
      getCurrentPositionProvider.overrideWithValue(
        () async => _pos(locationFix?.lat ?? 0, locationFix?.lng ?? 0),
      ),
      locationProvider.overrideWith(
        (ref) => locationFix == null
            ? const Stream<Position>.empty()
            : Stream.value(_pos(locationFix.lat, locationFix.lng)),
      ),
      patinaOverlayEnabledProvider.overrideWith(_PatinaOffNotifier.new),
      patinaPipelineProvider.overrideWithValue(pipeline),
      patinaVectorOverlayProvider.overrideWith(() => vectorNotifier),
    ],
  );
  addTearDown(container.dispose);

  // Forces patinaVectorOverlayProvider to build (attaching vectorNotifier to
  // its Riverpod element) regardless of which pipeline map_screen itself
  // reads — a test calls vectorNotifier.publish(...)/records its callbacks
  // directly, bypassing map_screen's own (pipeline-gated) reads of it.
  container.read(patinaVectorOverlayProvider);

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

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });

  group('vector pipeline selected', () {
    testWidgets('a published shard frame adds its one source and four filtered '
        'layers at the shared kFarLayer anchor', (tester) async {
      final platform = FakeMapLibrePlatform();
      final vectorNotifier = _FakeVectorNotifier();
      await _pumpReadyMapScreen(
        tester,
        platform: platform,
        pipeline: PatinaPipeline.vector,
        vectorNotifier: vectorNotifier,
      );
      platform.reset();

      vectorNotifier.publish({1: _shardFrame(1)});
      await tester.pumpAndSettle();

      final sourceCalls = platform.callsFor('addSource');
      expect(sourceCalls.length, 1);
      expect(sourceCalls.single.positionalArgs[0], 'patina-shard-1');
      // MapLibre's own source default (0.375) collapses sub-tolerance
      // geometry — patina delivers exact vertices, so the shard source
      // opts simplification out entirely.
      final sourceProperties =
          sourceCalls.single.positionalArgs[1] as GeojsonSourceProperties;
      expect(sourceProperties.tolerance, kDefaultPatinaGeojsonTolerance);
      expect(sourceProperties.buffer, kDefaultPatinaGeojsonBuffer);
      expect(sourceProperties.data, assembleShardGeoJson(_membersFor(1)));

      final fillCalls = platform.callsFor('addFillLayer');
      final lineCalls = platform.callsFor('addLineLayer');
      expect(fillCalls.length, 2);
      expect(lineCalls.length, 2);
      expect(fillCalls.map((c) => c.positionalArgs[1]), [
        'patina-shard-1-ground-layer',
        'patina-shard-1-building-layer',
      ]);
      expect(lineCalls.map((c) => c.positionalArgs[1]), [
        'patina-shard-1-road-layer',
        'patina-shard-1-waterway-layer',
      ]);
      // Every layer reads the shard's single shared source.
      for (final call in [...fillCalls, ...lineCalls]) {
        expect(call.positionalArgs[0], 'patina-shard-1');
        expect(call.namedArgs['belowLayerId'], kFarLayer);
        expect(call.namedArgs['enableInteraction'], false);
      }
      expect(
        fillCalls
            .firstWhere(
              (c) => c.positionalArgs[1] == 'patina-shard-1-ground-layer',
            )
            .namedArgs['filter'],
        kPatinaGroundFillFilter,
      );
      expect(
        fillCalls
            .firstWhere(
              (c) => c.positionalArgs[1] == 'patina-shard-1-building-layer',
            )
            .namedArgs['filter'],
        kPatinaBuildingFillFilter,
      );
      expect(
        lineCalls
            .firstWhere(
              (c) => c.positionalArgs[1] == 'patina-shard-1-road-layer',
            )
            .namedArgs['filter'],
        kPatinaRoadLineFilter,
      );
      expect(
        lineCalls
            .firstWhere(
              (c) => c.positionalArgs[1] == 'patina-shard-1-waterway-layer',
            )
            .namedArgs['filter'],
        kPatinaWaterwayLineFilter,
      );
    });

    testWidgets(
      'a paintVersion bump republishes paint only — four setLayerProperties '
      'and no source or layer-add operations',
      (tester) async {
        final platform = FakeMapLibrePlatform();
        final vectorNotifier = _FakeVectorNotifier();
        await _pumpReadyMapScreen(
          tester,
          platform: platform,
          pipeline: PatinaPipeline.vector,
          vectorNotifier: vectorNotifier,
        );

        vectorNotifier.publish({1: _shardFrame(1)});
        await tester.pumpAndSettle();
        platform.reset();

        vectorNotifier.publish({1: _shardFrame(1, paintVersion: 1)});
        await tester.pumpAndSettle();

        expect(platform.callsFor('addSource'), isEmpty);
        expect(platform.callsFor('addFillLayer'), isEmpty);
        expect(platform.callsFor('addLineLayer'), isEmpty);
        expect(platform.callsFor('removeLayer'), isEmpty);
        expect(platform.callsFor('removeSource'), isEmpty);

        final updateCalls = platform.callsFor('setLayerProperties');
        expect(updateCalls.length, 4);
        expect(updateCalls.map((c) => c.positionalArgs[0]).toSet(), {
          'patina-shard-1-ground-layer',
          'patina-shard-1-road-layer',
          'patina-shard-1-building-layer',
          'patina-shard-1-waterway-layer',
        });

        // Width bundled with colour on every line layer's update — never
        // colour alone (`setLayerProperties` serialises every field
        // including nulls, so a colour-only send would blank the width).
        final roadUpdate = updateCalls.firstWhere(
          (c) => c.positionalArgs[0] == 'patina-shard-1-road-layer',
        );
        final roadProps = roadUpdate.positionalArgs[1] as Map;
        expect(roadProps['line-color'], isNotNull);
        expect(roadProps['line-width'], isNotNull);
      },
    );

    testWidgets(
      'a removed shard removes its four layers before its one source',
      (tester) async {
        final platform = FakeMapLibrePlatform();
        final vectorNotifier = _FakeVectorNotifier();
        await _pumpReadyMapScreen(
          tester,
          platform: platform,
          pipeline: PatinaPipeline.vector,
          vectorNotifier: vectorNotifier,
        );

        vectorNotifier.publish({1: _shardFrame(1)});
        await tester.pumpAndSettle();
        platform.reset();

        vectorNotifier.publish(const {});
        await tester.pumpAndSettle();

        final removeLayerCalls = platform.callsFor('removeLayer');
        final removeSourceCalls = platform.callsFor('removeSource');
        expect(removeLayerCalls.length, 4);
        expect(removeSourceCalls.length, 1);
        expect(removeLayerCalls.map((c) => c.positionalArgs[0]).toSet(), {
          'patina-shard-1-ground-layer',
          'patina-shard-1-road-layer',
          'patina-shard-1-building-layer',
          'patina-shard-1-waterway-layer',
        });
        expect(removeSourceCalls.single.positionalArgs[0], 'patina-shard-1');

        final lastLayerRemoveIndex = platform.calls.lastIndexOf(
          removeLayerCalls.last,
        );
        final sourceRemoveIndex = platform.calls.indexOf(
          removeSourceCalls.single,
        );
        expect(lastLayerRemoveIndex, lessThan(sourceRemoveIndex));
      },
    );

    testWidgets('a style reload re-adds every published shard', (tester) async {
      final platform = FakeMapLibrePlatform();
      final vectorNotifier = _FakeVectorNotifier();
      await _pumpReadyMapScreen(
        tester,
        platform: platform,
        pipeline: PatinaPipeline.vector,
        vectorNotifier: vectorNotifier,
      );

      vectorNotifier.publish({1: _shardFrame(1)});
      await tester.pumpAndSettle();
      platform.reset();

      platform.onMapStyleLoadedPlatform.call(null);
      await tester.pumpAndSettle();

      // A style reload re-adds map_screen's entire style (every source/
      // layer, not only the patina shard) plus the plugin's own annotation
      // managers, so these assertions filter to the shard's own ids rather
      // than asserting a flat call count.
      bool touchesShard(PlatformCall call) =>
          call.positionalArgs.isNotEmpty &&
          call.positionalArgs.first is String &&
          (call.positionalArgs.first as String).startsWith('patina-shard-');

      final shardSourceCalls = platform
          .callsFor('addSource')
          .where(touchesShard)
          .toList();
      expect(shardSourceCalls.length, 1);
      expect(platform.callsFor('addFillLayer').where(touchesShard).length, 2);
      expect(platform.callsFor('addLineLayer').where(touchesShard).length, 2);
      final reloadedProperties =
          shardSourceCalls.single.positionalArgs[1] as GeojsonSourceProperties;
      expect(reloadedProperties.data, assembleShardGeoJson(_membersFor(1)));
    });

    testWidgets('a camera settle forwards the shared corner capture and the '
        "location provider's last fix as userLocation", (tester) async {
      final platform = FakeMapLibrePlatform();
      final vectorNotifier = _FakeVectorNotifier();
      await _pumpReadyMapScreen(
        tester,
        platform: platform,
        pipeline: PatinaPipeline.vector,
        vectorNotifier: vectorNotifier,
        locationFix: (lat: 12.0, lng: 34.0),
      );

      platform.onCameraIdlePlatform.call(
        const CameraPosition(target: LatLng(1, 2), zoom: 15),
      );
      await tester.pumpAndSettle();

      expect(vectorNotifier.onCameraIdleCalls, isNotEmpty);
      final call = vectorNotifier.onCameraIdleCalls.last;
      expect(call.userLocation, (lat: 12.0, lng: 34.0));
      expect(call.pairs.length, 4);
    });

    testWidgets('a camera settle with no location fix falls back to the camera '
        'target as userLocation', (tester) async {
      final platform = FakeMapLibrePlatform();
      final vectorNotifier = _FakeVectorNotifier();
      await _pumpReadyMapScreen(
        tester,
        platform: platform,
        pipeline: PatinaPipeline.vector,
        vectorNotifier: vectorNotifier,
        locationFix: null,
      );

      platform.onCameraIdlePlatform.call(
        const CameraPosition(target: LatLng(5, 6), zoom: 15),
      );
      await tester.pumpAndSettle();

      expect(vectorNotifier.onCameraIdleCalls, isNotEmpty);
      final call = vectorNotifier.onCameraIdleCalls.last;
      expect(call.userLocation, (lat: 5.0, lng: 6.0));
    });

    testWidgets('system memory pressure forwards to the vector notifier', (
      tester,
    ) async {
      final platform = FakeMapLibrePlatform();
      final vectorNotifier = _FakeVectorNotifier();
      await _pumpReadyMapScreen(
        tester,
        platform: platform,
        pipeline: PatinaPipeline.vector,
        vectorNotifier: vectorNotifier,
      );

      WidgetsBinding.instance.handleMemoryPressure();
      await tester.pump();

      expect(vectorNotifier.onMemoryPressureCallCount, 1);
    });
  });

  group('geojsonTolerance is constructor-settable', () {
    test('a non-default value flows into every addSource call, not just the '
        "binding's own shipped default", () async {
      final platform = FakeMapLibrePlatform();
      final controller = MapLibreMapController(
        maplibrePlatform: platform,
        annotationOrder: const [],
        annotationConsumeTapEvents: const [],
      );
      final binding = PatinaVectorBinding(
        readPublished: () => {1: _shardFrame(1)},
        geojsonTolerance: 1.5,
      );

      await binding.onStyleLoaded(controller);

      final sourceCalls = platform.callsFor('addSource');
      expect(sourceCalls.length, 1);
      final properties =
          sourceCalls.single.positionalArgs[1] as GeojsonSourceProperties;
      expect(properties.tolerance, 1.5);
    });
  });

  group('geojsonBuffer is constructor-settable', () {
    test('a non-default value flows into every addSource call, not just the '
        "binding's own shipped default", () async {
      final platform = FakeMapLibrePlatform();
      final controller = MapLibreMapController(
        maplibrePlatform: platform,
        annotationOrder: const [],
        annotationConsumeTapEvents: const [],
      );
      final binding = PatinaVectorBinding(
        readPublished: () => {1: _shardFrame(1)},
        geojsonBuffer: 32,
      );

      await binding.onStyleLoaded(controller);

      final sourceCalls = platform.callsFor('addSource');
      expect(sourceCalls.length, 1);
      final properties =
          sourceCalls.single.positionalArgs[1] as GeojsonSourceProperties;
      expect(properties.buffer, 32);
    });
  });

  group('bitmap pipeline selected (default)', () {
    testWidgets(
      'publishing a vector frame produces zero controller operations',
      (tester) async {
        final platform = FakeMapLibrePlatform();
        final vectorNotifier = _FakeVectorNotifier();
        await _pumpReadyMapScreen(
          tester,
          platform: platform,
          pipeline: PatinaPipeline.bitmap,
          vectorNotifier: vectorNotifier,
        );
        platform.reset();

        vectorNotifier.publish({1: _shardFrame(1)});
        await tester.pumpAndSettle();

        bool touchesShard(PlatformCall call) =>
            call.positionalArgs.isNotEmpty &&
            call.positionalArgs.first is String &&
            (call.positionalArgs.first as String).startsWith('patina-shard-');

        expect(platform.calls.where(touchesShard), isEmpty);
      },
    );

    testWidgets('system memory pressure does not reach the vector notifier', (
      tester,
    ) async {
      final platform = FakeMapLibrePlatform();
      final vectorNotifier = _FakeVectorNotifier();
      await _pumpReadyMapScreen(
        tester,
        platform: platform,
        pipeline: PatinaPipeline.bitmap,
        vectorNotifier: vectorNotifier,
      );

      WidgetsBinding.instance.handleMemoryPressure();
      await tester.pump();

      expect(vectorNotifier.onMemoryPressureCallCount, 0);
    });
  });
}
