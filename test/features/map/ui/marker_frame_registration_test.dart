import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/patina_vector_overlay_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';
import 'package:geo_social/features/map/ui/marker_frame_images.dart';

import '../../../support/fake_maplibre_platform.dart';
import '../../../support/fake_patina_vector_notifier.dart';

/// Mirrors `patina_vector_binding_test.dart`'s own null map API — these tests
/// don't care about fetched content, only the style-load registration calls.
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

/// Mounts a real [MapScreen] against [platform] and drives it through
/// platform-view creation and style-load, mirroring
/// `patina_vector_binding_test.dart`'s own helper of the same shape.
Future<void> _pumpReadyMapScreen(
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
      patinaVectorOverlayProvider.overrideWith(FakePatinaVectorNotifier.new),
    ],
  );
  addTearDown(container.dispose);
  container.read(patinaVectorOverlayProvider);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: MapScreen()),
    ),
  );
  await tester.pumpAndSettle();

  await _triggerStyleLoaded(tester, platform);
}

/// Fires the fake platform's style-loaded event and waits for
/// `_onStyleLoaded` to finish registering the marker frame images.
///
/// `_onStyleLoaded` now does real `dart:ui` image composition (PNG encode,
/// pixel-buffer decode) before it touches the controller at all — genuine
/// engine-callback async work that the pumped test clock doesn't drive, so
/// awaiting it needs the real event loop `tester.runAsync` provides, not
/// `pumpAndSettle`'s frame-scheduling loop.
Future<void> _triggerStyleLoaded(
  WidgetTester tester,
  FakeMapLibrePlatform platform,
) async {
  await tester.runAsync(() async {
    platform.onMapStyleLoadedPlatform.call(null);
    for (var i = 0; i < 100 && platform.callsFor('addImage').length < 4; i++) {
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

  testWidgets(
    'style load registers the four marker frame images with the right sdf flag',
    (tester) async {
      final platform = FakeMapLibrePlatform();
      await _pumpReadyMapScreen(tester, platform: platform);

      final calls = platform.callsFor('addImage');
      final sdfByName = {
        for (final call in calls)
          call.positionalArgs[0] as String: call.positionalArgs[1] as bool,
      };

      expect(sdfByName, {
        kMarkerFramePhotoImage: true,
        kMarkerFrameTextImage: true,
        kMarkerFramePhotoSkeletonImage: false,
        kMarkerFrameTextSkeletonImage: false,
      });
    },
  );

  testWidgets('no symbol layer references the registered images yet', (
    tester,
  ) async {
    final platform = FakeMapLibrePlatform();
    await _pumpReadyMapScreen(tester, platform: platform);

    final iconImages = platform
        .callsFor('addSymbolLayer')
        .map((c) => (c.positionalArgs[2] as Map)['icon-image'])
        .where((iconImage) => iconImage != null)
        .toSet();

    for (final name in [
      kMarkerFramePhotoImage,
      kMarkerFrameTextImage,
      kMarkerFramePhotoSkeletonImage,
      kMarkerFrameTextSkeletonImage,
    ]) {
      expect(iconImages, isNot(contains(name)));
    }
  });

  testWidgets('a style reload re-registers all four images', (tester) async {
    final platform = FakeMapLibrePlatform();
    await _pumpReadyMapScreen(tester, platform: platform);
    platform.reset();

    await _triggerStyleLoaded(tester, platform);

    expect(platform.callsFor('addImage'), hasLength(4));
  });
}
