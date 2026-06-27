import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:geo_social/core/models/discovery_cell.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/models/post_point.dart';
import 'package:geo_social/core/navigation/panel_height_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/discovery_fetch_provider.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import 'package:geo_social/features/map/detail_points_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';

import '../../../support/fixtures.dart';

class _NullDetailPointsApi implements DetailPointsApi {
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
    detailPointsApiProvider.overrideWithValue(_NullDetailPointsApi()),
    discoveryApiProvider.overrideWithValue(_NullDiscoveryApi()),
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
