/// Pins `settledCameraPoseProvider`'s update cadence against a real
/// `MapScreen` host tree: a camera move must never publish a pose, and a
/// camera idle must publish exactly the settled pose's own fields.
library;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/patina_vector_overlay_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';
import 'package:geo_social/features/map/settled_camera_pose_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';

import '../../../support/fake_maplibre_platform.dart';
import '../../../support/fake_patina_vector_notifier.dart';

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

class FakePreviewSelectionNotifier extends PreviewSelectionNotifier {
  @override
  PreviewSlotAssignment build() => (selected: const [], slots: const {});
}

Future<ProviderContainer> _pumpMapScreen(
  WidgetTester tester, {
  required FakeMapLibrePlatform platform,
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
      previewSelectionProvider.overrideWith(
        () => FakePreviewSelectionNotifier(),
      ),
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

Future<void> _triggerStyleLoaded(
  WidgetTester tester,
  FakeMapLibrePlatform platform,
) async {
  await tester.runAsync(() async {
    platform.onMapStyleLoadedPlatform.call(null);
    for (var i = 0; i < 600; i++) {
      final layered = platform
          .callsFor('addSymbolLayer')
          .any((c) => c.positionalArgs[1] == 'card-layer');
      if (layered) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group(
    'settled camera pose through the real screen',
    skip:
        'patina migration phase 1 (camera) revives this — every test here '
        'drives the pose through a real MapScreen + FakeMapLibrePlatform, '
        'which never attaches with MapLibreMap unmounted (see '
        'map_screen.dart\'s patina-migration comments)',
    () {
      testWidgets('a camera move does not publish a settled pose', (
        tester,
      ) async {
        final platform = FakeMapLibrePlatform();
        final container = await _pumpMapScreen(tester, platform: platform);
        await _triggerStyleLoaded(tester, platform);

        final beforeMove = container.read(settledCameraPoseProvider);

        platform.onCameraMovePlatform.call(
          const CameraPosition(
            target: LatLng(12, 34),
            zoom: 14,
            bearing: 90,
            tilt: 30,
          ),
        );
        await tester.pump();

        expect(container.read(settledCameraPoseProvider), beforeMove);
      });

      testWidgets(
        'a camera idle publishes the settled pose, viewport size and insets',
        (tester) async {
          final platform = FakeMapLibrePlatform();
          final container = await _pumpMapScreen(tester, platform: platform);
          await _triggerStyleLoaded(tester, platform);

          const pose = CameraPosition(
            target: LatLng(12.5, 34.25),
            zoom: 14.5,
            bearing: 90.0,
            tilt: 30.0,
          );
          platform.onCameraMovePlatform.call(pose);
          await tester.pump();
          platform.onCameraIdlePlatform.call(pose);
          await tester.pumpAndSettle();

          final published = container.read(settledCameraPoseProvider);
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
        },
      );
    },
  );
}
