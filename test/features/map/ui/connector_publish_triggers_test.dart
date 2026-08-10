import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/patina_vector_overlay_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';

import '../../../support/fake_maplibre_platform.dart';
import '../../../support/fake_patina_vector_notifier.dart';

/// Mirrors `patina_vector_binding_test.dart`'s own null map API — these tests
/// don't care about fetched near/far content (previewSelectionProvider is
/// overridden directly), only about the connector publish wiring.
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

/// A directly-publishable stand-in for [PreviewSelectionNotifier] — skips the
/// real clusters/viewport pipeline so a test can assert on a selection change
/// in isolation, mirroring `FakePatinaVectorNotifier`'s role for the vector
/// overlay. [_initial] lets a test control whether the selection is already
/// non-empty by the time `map_screen` first builds, since that ordering is
/// exactly what distinguishes the style-loaded/selection-ready trigger from
/// the ordinary selection-changed one.
class FakePreviewSelectionNotifier extends PreviewSelectionNotifier {
  FakePreviewSelectionNotifier([PreviewSlotAssignment? initial])
    : _initial = initial ?? (selected: const [], slots: const {});

  final PreviewSlotAssignment _initial;

  @override
  PreviewSlotAssignment build() => _initial;

  void publish(PreviewSlotAssignment next) => state = next;
}

/// A single-member cluster seated exactly on the screen's default camera
/// target, so [CameraProjection.project] always succeeds without a test
/// having to reason about the fake platform's viewport.
MarkerCluster _cluster(String id) => MarkerCluster(
  seed: NearPoint(
    id: id,
    lat: 51.5074,
    lng: -0.1278,
    score: 0,
    publishedAt: DateTime.utc(2026, 1, 1),
    visibility: Visibility.public,
    isFriend: false,
    isOwn: false,
    postType: PostType.textOnly,
  ),
  count: 1,
  radiusMetres: 100,
  spread: 0,
  memberIds: [id],
  hull: const [],
  centroid: (lat: 51.5074, lng: -0.1278),
);

/// Mounts a real [MapScreen] against [platform] and [previewNotifier], up to
/// (but not including) the native style-loaded event — a test that needs to
/// control exactly when style load lands relative to the selection calls
/// [triggerStyleLoaded] itself; one that just needs a fully ready screen
/// calls it immediately after this returns.
Future<ProviderContainer> _pumpMapScreen(
  WidgetTester tester, {
  required FakeMapLibrePlatform platform,
  required FakePreviewSelectionNotifier previewNotifier,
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
      patinaVectorOverlayProvider.overrideWith(
        () => FakePatinaVectorNotifier(),
      ),
      previewSelectionProvider.overrideWith(() => previewNotifier),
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

  return container;
}

/// Fires the fake platform's style-loaded event and waits for `_onStyleLoaded`
/// to finish — real `dart:ui` image composition (marker frame + connector
/// registration) needs the real event loop `tester.runAsync` provides, not
/// `pumpAndSettle`'s frame-scheduling loop. Mirrors
/// `patina_vector_binding_test.dart`'s own helper.
Future<void> _triggerStyleLoaded(
  WidgetTester tester,
  FakeMapLibrePlatform platform,
) async {
  await tester.runAsync(() async {
    platform.onMapStyleLoadedPlatform.call(null);
    for (var i = 0; i < 600; i++) {
      final layered = platform
          .callsFor('addSymbolLayer')
          .any((c) => c.positionalArgs[1] == kCardLayer);
      if (layered) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  await tester.pumpAndSettle();
}

List<PlatformCall> _connectorWrites(FakeMapLibrePlatform platform) => platform
    .callsFor('setGeoJsonSource')
    .where((c) => c.positionalArgs[0] == kConnectorSource)
    .toList();

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group(
    'connector publish wiring through the real screen',
    skip:
        'patina migration phase 4 (markers) revives this — every test here '
        'drives the connector layer through a real MapScreen + '
        'FakeMapLibrePlatform, which never attaches with MapLibreMap '
        'unmounted (see map_screen.dart\'s patina-migration comments)',
    () {
      testWidgets(
        'a selection change while the camera is settled republishes the '
        'connector source',
        (tester) async {
          final platform = FakeMapLibrePlatform();
          final previewNotifier = FakePreviewSelectionNotifier();
          await _pumpMapScreen(
            tester,
            platform: platform,
            previewNotifier: previewNotifier,
          );
          await _triggerStyleLoaded(tester, platform);
          platform.reset();

          previewNotifier.publish((selected: [_cluster('a')], slots: {'a': 0}));
          await tester.pumpAndSettle();

          final writes = _connectorWrites(platform);
          expect(writes.length, 1);
          final geojson =
              writes.single.positionalArgs[1] as Map<String, dynamic>;
          expect((geojson['features'] as List).isNotEmpty, isTrue);
        },
      );

      testWidgets(
        'a selection change while the camera is moving does not republish',
        (tester) async {
          final platform = FakeMapLibrePlatform();
          final previewNotifier = FakePreviewSelectionNotifier();
          await _pumpMapScreen(
            tester,
            platform: platform,
            previewNotifier: previewNotifier,
          );
          await _triggerStyleLoaded(tester, platform);

          platform.onCameraMovePlatform.call(
            const CameraPosition(target: LatLng(51.5074, -0.1278), zoom: 15),
          );
          await tester.pump();
          platform.reset();

          previewNotifier.publish((selected: [_cluster('a')], slots: {'a': 0}));
          await tester.pumpAndSettle();

          expect(_connectorWrites(platform), isEmpty);
        },
      );

      testWidgets(
        'style load and an already-ready selection together publish the '
        'connector source exactly once, without waiting for a camera idle',
        (tester) async {
          final platform = FakeMapLibrePlatform();
          final previewNotifier = FakePreviewSelectionNotifier((
            selected: [_cluster('a')],
            slots: {'a': 0},
          ));
          await _pumpMapScreen(
            tester,
            platform: platform,
            previewNotifier: previewNotifier,
          );

          // Nothing has published yet: style hasn't loaded, and no idle has
          // fired (only _onCameraIdle's own unconditional publish could have
          // otherwise beaten this trigger to it).
          expect(_connectorWrites(platform), isEmpty);

          await _triggerStyleLoaded(tester, platform);

          final writes = _connectorWrites(platform);
          expect(writes.length, 1);
          final geojson =
              writes.single.positionalArgs[1] as Map<String, dynamic>;
          expect((geojson['features'] as List).isNotEmpty, isTrue);
        },
      );

      testWidgets(
        'selection identity churn with an unchanged derived feature set '
        'performs no additional source write',
        (tester) async {
          final platform = FakeMapLibrePlatform();
          final previewNotifier = FakePreviewSelectionNotifier();
          await _pumpMapScreen(
            tester,
            platform: platform,
            previewNotifier: previewNotifier,
          );
          await _triggerStyleLoaded(tester, platform);

          previewNotifier.publish((selected: [_cluster('a')], slots: {'a': 0}));
          await tester.pumpAndSettle();
          platform.reset();

          // A new selected list and cluster instance for the same seed under an
          // unmoved camera — the trigger still fires (selection state changed
          // identity), but the connector features it derives are byte-identical
          // to what's already published.
          previewNotifier.publish((selected: [_cluster('a')], slots: {'a': 0}));
          await tester.pumpAndSettle();

          expect(_connectorWrites(platform), isEmpty);
        },
      );

      group('Interaction latch', () {
        /// Drives [controlKey] (`control-compass` or `control-pitch`) through a
        /// full hold round trip against a screen whose connectors are already
        /// published: engaging hides exactly once, a move+idle storm mid-hold
        /// writes nothing further, and releasing republishes exactly once.
        Future<void> expectLatchRoundTrip(
          WidgetTester tester,
          Key controlKey,
        ) async {
          final platform = FakeMapLibrePlatform();
          final previewNotifier = FakePreviewSelectionNotifier();
          await _pumpMapScreen(
            tester,
            platform: platform,
            previewNotifier: previewNotifier,
          );
          await _triggerStyleLoaded(tester, platform);
          previewNotifier.publish((selected: [_cluster('a')], slots: {'a': 0}));
          await tester.pumpAndSettle();
          platform.reset();

          final gesture = await tester.startGesture(
            tester.getCenter(find.byKey(controlKey)),
          );
          addTearDown(() async {
            if (tester.binding.hasScheduledFrame) await gesture.up();
          });
          // Well past touch slop, so the pan route engages immediately rather
          // than waiting out the long-press threshold.
          await gesture.moveBy(const Offset(0, -40));
          await tester.pump();

          final hideWrites = _connectorWrites(platform);
          expect(hideWrites.length, 1);
          expect(
            (hideWrites.single.positionalArgs[1]
                as Map<String, dynamic>)['features'],
            isEmpty,
          );
          platform.reset();

          // Stands in for a hold's per-tick moveCamera write, each of which
          // fires a native idle on the real plugin.
          const stormPosition = CameraPosition(
            target: LatLng(51.5074, -0.1278),
            zoom: 15,
          );
          for (var i = 0; i < 5; i++) {
            platform.onCameraMovePlatform.call(stormPosition);
            platform.onCameraIdlePlatform.call(stormPosition);
          }
          await tester.pumpAndSettle();
          expect(_connectorWrites(platform), isEmpty);

          await gesture.up();
          await tester.pumpAndSettle();

          final publishWrites = _connectorWrites(platform);
          expect(publishWrites.length, 1);
          expect(
            (publishWrites.single.positionalArgs[1]
                as Map<String, dynamic>)['features'],
            isNotEmpty,
          );
        }

        testWidgets(
          'a compass hold-adjust hold hides on engage, survives a move/idle '
          'storm, and republishes once on release',
          (tester) =>
              expectLatchRoundTrip(tester, const Key('control-compass')),
        );

        testWidgets(
          'a pitch hold-adjust hold hides on engage, survives a move/idle '
          'storm, and republishes once on release',
          (tester) => expectLatchRoundTrip(tester, const Key('control-pitch')),
        );

        testWidgets(
          'a selection change during a hold publishes on release, not during',
          (tester) async {
            final platform = FakeMapLibrePlatform();
            final previewNotifier = FakePreviewSelectionNotifier();
            await _pumpMapScreen(
              tester,
              platform: platform,
              previewNotifier: previewNotifier,
            );
            await _triggerStyleLoaded(tester, platform);
            previewNotifier.publish((
              selected: [_cluster('a')],
              slots: {'a': 0},
            ));
            await tester.pumpAndSettle();

            final gesture = await tester.startGesture(
              tester.getCenter(find.byKey(const Key('control-pitch'))),
            );
            addTearDown(() async {
              if (tester.binding.hasScheduledFrame) await gesture.up();
            });
            await gesture.moveBy(const Offset(0, -40));
            await tester.pump();
            platform.reset();

            previewNotifier.publish((
              selected: [_cluster('b')],
              slots: {'b': 0},
            ));
            await tester.pumpAndSettle();

            expect(_connectorWrites(platform), isEmpty);

            await gesture.up();
            await tester.pumpAndSettle();

            final writes = _connectorWrites(platform);
            expect(writes.length, 1);
            final geojson =
                writes.single.positionalArgs[1] as Map<String, dynamic>;
            final features = geojson['features'] as List;
            final seedIds = features
                .map((f) => (f as Map)['properties'] as Map)
                .map((p) => p['seedId'])
                .toSet();
            expect(seedIds, {'b'});
          },
        );
      });
    },
  );
}
