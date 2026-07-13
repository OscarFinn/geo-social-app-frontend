import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/navigation/panel_height_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';

import '../../../support/fixtures.dart';

/// Resolves every call immediately with an empty payload — the widget tests
/// below only need the sweep to settle without touching the network.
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

// Returns a container with a fixed GPS position via the FAB seam and the stream.
ProviderContainer _containerWithLocation(double lat, double lng) {
  final c = ProviderContainer(overrides: [
    getCurrentPositionProvider.overrideWithValue(() async => _pos(lat, lng)),
    locationProvider.overrideWith((ref) => Stream.value(_pos(lat, lng))),
    mapApiProvider.overrideWithValue(_NullMapApi()),
  ]);
  addTearDown(c.dispose);
  return c;
}

/// Disposes the widget tree and pumps so the compose form's deferred body-save
/// fires, leaving no zero-duration timer pending past the test. Call at the end
/// of any test that leaves a [PostComposeForm] mounted.
Future<void> _drainComposeForm(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });

  group('MapScreen', () {
    group('given the map screen is shown', () {
      testWidgets(
        'when rendered, then the map widget is present',
        (tester) async {
          await tester.pumpWidget(
            const ProviderScope(
              child: MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byType(MapLibreMap), findsOneWidget);
        },
      );

      testWidgets(
        'when rendered, then the create-post FAB is present',
        (tester) async {
          await tester.pumpWidget(
            const ProviderScope(
              child: MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byKey(const Key('fab-create')), findsOneWidget);
        },
      );

      testWidgets(
        'when rendered, then the profile FAB is present',
        (tester) async {
          await tester.pumpWidget(
            const ProviderScope(
              child: MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byKey(const Key('fab-profile')), findsOneWidget);
        },
      );

      testWidgets(
        'when a panel entry is pushed, then the FABs are hidden',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byKey(const Key('fab-create')), findsOneWidget);

          container
              .read(panelStackProvider.notifier)
              .push(const UserSearchEntry());
          await tester.pump();

          expect(find.byKey(const Key('fab-create')), findsNothing);
        },
      );

      testWidgets(
        'when a fresh CreatePostEntry is pushed, then the sheet settles at large',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container
              .read(panelStackProvider.notifier)
              .push(const CreatePostEntry());
          await tester.pumpAndSettle();

          expect(container.read(panelHeightProvider), PanelHeight.large);
          await _drainComposeForm(tester);
        },
      );

      testWidgets(
        'when a draft-edit CreatePostEntry is pushed, then the sheet settles at large',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container.read(panelStackProvider.notifier).push(
            CreatePostEntry(draft: buildPost(id: 'd1', lat: 51.5, lng: -0.1)),
          );
          await tester.pumpAndSettle();

          expect(container.read(panelHeightProvider), PanelHeight.large);
          await _drainComposeForm(tester);
        },
      );
    });

    group('create-post pin capture', () {
      testWidgets(
        'tapping the pin FAB activates the surface and shows options bar',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();

          expect(container.read(createPostProvider).active, isTrue);
          expect(container.read(panelStackProvider), isEmpty);
          // FAB places the pin immediately, so the options bar is visible.
          expect(find.byKey(const Key('pin-cancel')), findsOneWidget);
          expect(find.byKey(const Key('pin-save-draft')), findsOneWidget);
          expect(find.byKey(const Key('pin-create-post')), findsOneWidget);
        },
      );

      testWidgets(
        'when location has no fix, tapping FAB does not activate the surface',
        (tester) async {
          final container = ProviderContainer(overrides: [
            // One-shot seam throws (e.g. plugin not available).
            getCurrentPositionProvider.overrideWithValue(
              () async => throw Exception('no gps'),
            ),
            // Ambient stream empty → no last-known fallback.
            locationProvider.overrideWith((ref) => const Stream.empty()),
          ]);
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();

          expect(container.read(createPostProvider).active, isFalse);
          expect(container.read(panelStackProvider), isEmpty);
        },
      );

      testWidgets(
        'FABs are hidden while the create-post surface is active',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byKey(const Key('fab-create')), findsOneWidget);

          container.read(createPostProvider.notifier).beginCreate();
          await tester.pump();

          expect(find.byKey(const Key('fab-create')), findsNothing);
        },
      );

      testWidgets(
        'pin overlay is shown while active (before placed)',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byKey(const Key('pin-overlay')), findsNothing);

          container.read(createPostProvider.notifier).beginCreate();
          await tester.pump();

          final gd =
              tester.widget<GestureDetector>(find.byKey(const Key('pin-overlay')));
          expect(gd.onPanUpdate, isNotNull);
          // Options bar hidden — not yet placed.
          expect(find.byKey(const Key('pin-cancel')), findsNothing);
        },
      );

      testWidgets(
        'Cancel exits the surface and hides the overlay',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('pin-cancel')), findsOneWidget);

          await tester.tap(find.byKey(const Key('pin-cancel')));
          await tester.pump();

          expect(container.read(createPostProvider).active, isFalse);
          expect(find.byKey(const Key('pin-overlay')), findsNothing);
        },
      );

      testWidgets(
        'Create post button opens the compose panel',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('pin-create-post')));
          await tester.pump();

          expect(container.read(panelStackProvider), const [CreatePostEntry()]);
          await _drainComposeForm(tester);
        },
      );

      testWidgets(
        'pin overlay is gone once the compose panel is open',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          container.read(createPostProvider.notifier).beginCreate();
          container.read(panelStackProvider.notifier).push(const CreatePostEntry());
          await tester.pump();

          expect(find.byKey(const Key('pin-overlay')), findsNothing);
          await _drainComposeForm(tester);
        },
      );
    });
  });
}
