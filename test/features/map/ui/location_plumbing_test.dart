/// Coverage for `MapLocationCoordinator`'s engine fix feed: locationProvider fixes
/// reaching `MapPatinaState.setLocation` (accuracy as given, heading only
/// when valid, never cleared) -- see camera_plumbing_test.dart's doc comment
/// for why a live StreamController, not the plain empty stream, is needed to
/// drive a fresh fix through the provider.
library;

import 'dart:async';

import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:map_patina/map_patina.dart';
import 'package:map_patina/testing.dart';

import 'package:dio/dio.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/location_current_fn_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay.dart';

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

Position _pos(
  double lat,
  double lng, {
  double accuracy = 5,
  double heading = 0,
}) => Position(
  latitude: lat,
  longitude: lng,
  timestamp: DateTime.now(),
  accuracy: accuracy,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: heading,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

class _FakePreviewSelectionNotifier extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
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
      networkHealthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
      ),
      locationCurrentFnProvider.overrideWithValue(() async => _pos(0, 0)),
      locationProvider.overrideWith(
        (ref) => locationStream ?? const Stream<Position>.empty(),
      ),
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

  group('setLocation feed', () {
    testWidgets('a fix forwards lng/lat/accuracy to setLocation', (
      tester,
    ) async {
      final locationController = StreamController<Position>();
      addTearDown(locationController.close);
      await _pumpMapScreen(tester, locationStream: locationController.stream);
      final bindings = RecordingMapBindings();
      await attachMapPatinaEngine(tester, bindings: bindings);

      locationController.add(_pos(12.5, 34.5, accuracy: 18));
      await tester.pump();

      final call = bindings.calls.lastWhere(
        (c) => c.method == 'mapSetLocation',
      );
      expect(call.args['lat'], 12.5);
      expect(call.args['lng'], 34.5);
      expect(call.args['accuracyM'], 18.0);
    });

    testWidgets('a valid heading crosses through unchanged', (tester) async {
      final locationController = StreamController<Position>();
      addTearDown(locationController.close);
      await _pumpMapScreen(tester, locationStream: locationController.stream);
      final bindings = RecordingMapBindings();
      await attachMapPatinaEngine(tester, bindings: bindings);

      locationController.add(_pos(1, 2, heading: 88));
      await tester.pump();

      final call = bindings.calls.lastWhere(
        (c) => c.method == 'mapSetLocation',
      );
      expect(call.args['headingDeg'], 88.0);
    });

    testWidgets(
      'an invalid (negative) heading crosses as no heading, not the raw '
      'sentinel value',
      (tester) async {
        final locationController = StreamController<Position>();
        addTearDown(locationController.close);
        await _pumpMapScreen(tester, locationStream: locationController.stream);
        final bindings = RecordingMapBindings();
        await attachMapPatinaEngine(tester, bindings: bindings);

        locationController.add(_pos(1, 2, heading: -1));
        await tester.pump();

        final call = bindings.calls.lastWhere(
          (c) => c.method == 'mapSetLocation',
        );
        expect(call.args['headingDeg'], isNull);
      },
    );

    testWidgets('a second fix calls setLocation again and never clears', (
      tester,
    ) async {
      final locationController = StreamController<Position>();
      addTearDown(locationController.close);
      await _pumpMapScreen(tester, locationStream: locationController.stream);
      final bindings = RecordingMapBindings();
      await attachMapPatinaEngine(tester, bindings: bindings);

      locationController.add(_pos(1, 2));
      await tester.pump();
      locationController.add(_pos(3, 4));
      await tester.pump();

      final setCalls = bindings.calls
          .where((c) => c.method == 'mapSetLocation')
          .toList();
      expect(setCalls, hasLength(2));
      expect(setCalls.last.args['lat'], 3.0);
      expect(setCalls.last.args['lng'], 4.0);
      expect(
        bindings.calls.where((c) => c.method == 'mapClearLocation'),
        isEmpty,
        reason: 'the last fix must persist -- clearLocation is never called',
      );
    });

    testWidgets('nothing is pushed before the first fix', (tester) async {
      final locationController = StreamController<Position>();
      addTearDown(locationController.close);
      await _pumpMapScreen(tester, locationStream: locationController.stream);
      final bindings = RecordingMapBindings();
      await attachMapPatinaEngine(tester, bindings: bindings);

      expect(
        bindings.calls.where((c) => c.method == 'mapSetLocation'),
        isEmpty,
      );
    });
  });

  group('LocationPuckDot/LocationPuckCone mounting', () {
    testWidgets(
      'both mount topmost -- above MapPatina and the marker overlay, dot '
      'above cone',
      (tester) async {
        await _pumpMapScreen(tester);
        await attachMapPatinaEngine(tester, bindings: RecordingMapBindings());
        await tester.pump();

        // Pre-order traversal of the whole tree: for siblings under the
        // same Stack, this reflects the Stack's own children order (later
        // paints on top), same reasoning the marker overlay's own ordering
        // doc relies on.
        final order = tester
            .widgetList(
              find.byWidgetPredicate(
                (w) =>
                    w is MapPatina ||
                    w is MarkerOverlay ||
                    w is LocationPuckCone ||
                    w is LocationPuckDot,
              ),
            )
            .toList();

        final mapIndex = order.indexWhere((w) => w is MapPatina);
        final markerIndex = order.indexWhere((w) => w is MarkerOverlay);
        final coneIndex = order.indexWhere((w) => w is LocationPuckCone);
        final dotIndex = order.indexWhere((w) => w is LocationPuckDot);

        expect(mapIndex, isNonNegative);
        expect(markerIndex, isNonNegative);
        expect(coneIndex, isNonNegative);
        expect(dotIndex, isNonNegative);
        expect(coneIndex, greaterThan(mapIndex));
        expect(coneIndex, greaterThan(markerIndex));
        expect(dotIndex, greaterThan(coneIndex));
      },
    );

    testWidgets('mounting the dot sets the engine visibility flag', (
      tester,
    ) async {
      await _pumpMapScreen(tester);
      final bindings = RecordingMapBindings();
      await attachMapPatinaEngine(tester, bindings: bindings);
      await tester.pump();

      expect(
        bindings.calls.any(
          (c) =>
              c.method == 'mapSetLocationVisible' && c.args['visible'] == true,
        ),
        isTrue,
      );
    });
  });
}
