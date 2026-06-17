import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:geo_social/models/discovery_cell.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/models/post_point.dart';
import 'package:geo_social/core/navigation/panel_height_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/providers/sources/discovery_fetch_provider.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/providers/sources/pin_capture_provider.dart';
import 'package:geo_social/providers/sources/readable_points_provider.dart';
import 'package:geo_social/screens/map/map_screen.dart';

// Fake API implementations that return immediately with empty data so tests
// that provide a live location stream don't leave Dio HTTP timers pending.
class _NullReadablePointsApi implements ReadablePointsApi {
  static final _now = DateTime.utc(2026);
  @override
  Future<({List<PostPoint> points, DateTime snapshotAt})> getPoints(
          {required double lat, required double lng, required FilterState filter}) async =>
      (points: <PostPoint>[], snapshotAt: _now);
  @override
  Future<({List<PostPoint> upserts, List<String> removedIds, DateTime snapshotAt})>
      getPointsChanged(
              {required double lat,
              required double lng,
              required double prevLat,
              required double prevLng,
              required DateTime since,
              required FilterState filter}) async =>
          (upserts: <PostPoint>[], removedIds: <String>[], snapshotAt: _now);
  @override
  Future<({List<({String id, int score})> stats, DateTime snapshotAt})> getPointsStats(
          {required double lat,
          required double lng,
          required DateTime since,
          required FilterState filter}) async =>
      (stats: <({String id, int score})>[], snapshotAt: _now);
}

class _NullDiscoveryApi implements DiscoveryApi {
  static final _now = DateTime.utc(2026);
  @override
  Future<({List<DiscoveryCell> clusters, DateTime snapshotAt})> getDiscovery(
          {required double lat, required double lng, required FilterState filter}) async =>
      (clusters: <DiscoveryCell>[], snapshotAt: _now);
  @override
  Future<({List<DiscoveryCell> changed, List<String> removedCellIds, DateTime snapshotAt})>
      getDiscoveryChanged(
              {required double lat,
              required double lng,
              required double prevLat,
              required double prevLng,
              required DateTime since,
              required FilterState filter}) async =>
          (changed: <DiscoveryCell>[], removedCellIds: <String>[], snapshotAt: _now);
}

// Builds a Position at the given lat/lng with neutral sensor values.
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
        'when a fresh CreatePostEntry is pushed, then the sheet settles at compose',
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
        },
      );

      testWidgets(
        'when a draft-edit CreatePostEntry is pushed, then the sheet settles at compose',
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
              .push(const CreatePostEntry(draftId: 'd1'));
          await tester.pumpAndSettle();

          expect(container.read(panelHeightProvider), PanelHeight.large);
        },
      );
    });

    group('create-post pin capture', () {
      testWidgets(
        'tapping the pin FAB enters placement at the GPS fix and marks it placed — no panel',
        (tester) async {
          final container = ProviderContainer(overrides: [
            locationProvider.overrideWith((ref) => Stream.value(_pos(51.5, -0.1))),
            readablePointsApiProvider.overrideWithValue(_NullReadablePointsApi()),
            discoveryApiProvider.overrideWithValue(_NullDiscoveryApi()),
          ]);
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await tester.pump(); // let the location stream emit

          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pump();

          final capture = container.read(pinCaptureProvider);
          expect(capture.active, isTrue);
          expect(capture.placed, isTrue);
          expect(capture.anchorLat, 51.5);
          expect(capture.anchorLng, -0.1);
          expect(container.read(panelStackProvider), isEmpty);
        },
      );

      testWidgets(
        'when location has no fix yet, tapping create does not enter pin capture',
        (tester) async {
          final container = ProviderContainer(overrides: [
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
          await tester.pump();

          expect(container.read(pinCaptureProvider).active, isFalse);
          expect(container.read(panelStackProvider), isEmpty);
        },
      );

      testWidgets(
        'FABs are hidden during pin placement',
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
              .read(pinCaptureProvider.notifier)
              .enter(anchorLat: 51.5, anchorLng: -0.1);
          await tester.pump();

          expect(find.byKey(const Key('fab-create')), findsNothing);
        },
      );

      testWidgets(
        'options bar appears only once the pin is placed',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          final notifier = container.read(pinCaptureProvider.notifier);

          notifier.enter(anchorLat: 51.5, anchorLng: -0.1);
          await tester.pump();
          // Active but not placed: the pin overlay is up, options bar is not.
          expect(find.byKey(const Key('pin-overlay')), findsOneWidget);
          expect(find.byKey(const Key('pin-cancel')), findsNothing);

          notifier.place();
          await tester.pump();
          expect(find.byKey(const Key('pin-cancel')), findsOneWidget);
          expect(find.byKey(const Key('pin-save-draft')), findsOneWidget);
          expect(find.byKey(const Key('pin-create-post')), findsOneWidget);
        },
      );

      testWidgets(
        'Cancel exits pin capture',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          final notifier = container.read(pinCaptureProvider.notifier);
          notifier.enter(anchorLat: 51.5, anchorLng: -0.1);
          notifier.place();
          await tester.pump();

          await tester.tap(find.byKey(const Key('pin-cancel')));
          await tester.pump();

          expect(container.read(pinCaptureProvider).active, isFalse);
        },
      );

      testWidgets(
        'Create post opens the compose panel',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          final notifier = container.read(pinCaptureProvider.notifier);
          notifier.enter(anchorLat: 51.5, anchorLng: -0.1);
          notifier.place();
          await tester.pump();

          await tester.tap(find.byKey(const Key('pin-create-post')));
          await tester.pump();

          expect(container.read(panelStackProvider), const [CreatePostEntry()]);
        },
      );

      testWidgets(
        'pin overlay is shown while active and draggable',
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

          container
              .read(pinCaptureProvider.notifier)
              .enter(anchorLat: 51.5, anchorLng: -0.1);
          await tester.pump();

          final gd =
              tester.widget<GestureDetector>(find.byKey(const Key('pin-overlay')));
          expect(gd.onPanUpdate, isNotNull);
        },
      );

      testWidgets(
        'pin overlay is gone once CreatePostEntry is pushed',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          final notifier = container.read(pinCaptureProvider.notifier);
          notifier.enter(anchorLat: 51.5, anchorLng: -0.1);
          notifier.place();
          container.read(panelStackProvider.notifier).push(const CreatePostEntry());
          await tester.pump();

          expect(find.byKey(const Key('pin-overlay')), findsNothing);
        },
      );
    });
  });
}
