import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/map_focus_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';
import 'package:geo_social/features/social/friend_graph_provider.dart';
import 'package:geo_social/features/social/friend_request_view.dart';
import 'package:geo_social/features/social/relationship.dart';
import 'package:geo_social/features/social/user_card.dart';
import 'package:geo_social/features/social/user_profile.dart';
import 'package:geo_social/features/social/user_profile_provider.dart';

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

/// Resolves with no posts — enough for tests that push a [ClusterEntry] and
/// only care about the map/panel-stack side effects, not cluster content.
class _NullPagedPostsApi implements PagedPostsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => (const <Post>[], const <String, PostStats>{});
}

/// Resolves immediately with an empty profile — [ProfileEntry] renders the
/// "other user" view when no auth override is present (userId is ''), which
/// hits this seam; without a fake the real dio client leaves timers pending.
class _NullUsersApi implements UsersApi {
  @override
  Future<List<UserCard>> searchUsers(String q) async => [];

  @override
  Future<UserProfile> getUser(String id) async => UserProfile(
    id: id,
    username: 'user',
    friendCount: 0,
    postCount: 0,
    createdAt: DateTime(2026, 1, 1),
    relationship: Relationship.none,
  );

  @override
  Future<(List<Post>, Map<String, PostStats>)> getUserPosts(
    String id, {
    required double lat,
    required double lng,
    int limit = 50,
    int offset = 0,
  }) async => (const <Post>[], const <String, PostStats>{});
}

/// Resolves with an empty friend graph — same seam as [_NullUsersApi], hit by
/// [ProfileEntry]'s "other user" view via `friendGraphProvider`.
class _NullFriendsApi implements FriendsApi {
  @override
  Future<List<UserCard>> getFriends() async => [];
  @override
  Future<List<FriendRequestView>> getIncoming() async => [];
  @override
  Future<List<FriendRequestView>> getOutgoing() async => [];
  @override
  Future<Relationship> sendRequest(String addresseeId) async =>
      Relationship.requestSent;
  @override
  Future<void> acceptRequest(String requestId) async {}
  @override
  Future<void> deleteRequest(String requestId) async {}
  @override
  Future<void> removeFriend(String userId) async {}
}

// Returns a container with a fixed GPS position via the FAB seam and the stream.
ProviderContainer _containerWithLocation(double lat, double lng) {
  final c = ProviderContainer(overrides: [
    getCurrentPositionProvider.overrideWithValue(() async => _pos(lat, lng)),
    locationProvider.overrideWith((ref) => Stream.value(_pos(lat, lng))),
    mapApiProvider.overrideWithValue(_NullMapApi()),
    pagedPostsApiProvider.overrideWithValue(_NullPagedPostsApi()),
    // A GPS stream value triggers a real sweep, which gates on a health probe
    // — fake it so the sweep never reaches a real socket in these tests.
    healthProbeProvider.overrideWithValue(
      () async => (statusCode: 200, rttMs: 1.0),
    ),
    // Pushing ProfileEntry with no auth override renders the "other user"
    // view (userId ''), which hits these seams — fake them so it never
    // reaches a real dio client.
    usersApiProvider.overrideWithValue(_NullUsersApi()),
    friendsApiProvider.overrideWithValue(_NullFriendsApi()),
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

          expect(container.read(panelDetentProvider), PanelDetent.large);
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

          expect(container.read(panelDetentProvider), PanelDetent.large);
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

    group('pop-refocus (docs/ux-guidelines.md §7)', () {
      testWidgets(
        'popping from a pushed profile back to a cluster re-applies the '
        "cluster's seed focus",
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container.read(panelStackProvider.notifier).push(
                const ClusterEntry(
                  seedId: 'a',
                  memberIds: ['a'],
                  lat: 51.5,
                  lng: -0.1,
                  seedLat: 51.6,
                  seedLng: -0.2,
                ),
              );
          await tester.pump();
          expect(container.read(mapFocusProvider).lat, 51.6);
          expect(container.read(mapFocusProvider).lng, -0.2);

          container.read(panelStackProvider.notifier).push(const ProfileEntry());
          await tester.pump();
          expect(container.read(mapFocusProvider).lat, 51.5);
          expect(container.read(mapFocusProvider).lng, -0.1);

          container.read(panelStackProvider.notifier).pop();
          await tester.pump();

          expect(container.read(mapFocusProvider).lat, 51.6);
          expect(container.read(mapFocusProvider).lng, -0.2);
        },
      );

      testWidgets(
        'popping from a pushed profile back to a cluster re-applies its extent '
        'alongside its seed focus',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container.read(panelStackProvider.notifier).push(
                const ClusterEntry(
                  seedId: 'a',
                  memberIds: ['a', 'b'],
                  lat: 51.5,
                  lng: -0.1,
                  seedLat: 51.6,
                  seedLng: -0.2,
                  extentMetres: 120,
                ),
              );
          await tester.pump();
          expect(container.read(mapFocusProvider).extentMetres, 120);

          container.read(panelStackProvider.notifier).push(const ProfileEntry());
          await tester.pump();
          expect(container.read(mapFocusProvider).extentMetres, isNull);

          container.read(panelStackProvider.notifier).pop();
          await tester.pump();

          expect(container.read(mapFocusProvider).extentMetres, 120);
        },
      );

      testWidgets('popping the last panel entry clears map focus',
          (tester) async {
        final container = _containerWithLocation(51.5, -0.1);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();

        container.read(panelStackProvider.notifier).push(
              const ClusterEntry(
                seedId: 'a',
                memberIds: ['a'],
                lat: 51.5,
                lng: -0.1,
                seedLat: 51.6,
                seedLng: -0.2,
              ),
            );
        await tester.pump();
        expect(container.read(mapFocusProvider), isNot(MapFocus.empty));

        container.read(panelStackProvider.notifier).pop();
        await tester.pump();

        expect(container.read(mapFocusProvider), MapFocus.empty);
      });
    });

    group('post-detail focus (docs/ux-guidelines.md §7)', () {
      testWidgets(
        'pushing a PostDetailEntry applies its lat/lng as map focus',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container.read(panelStackProvider.notifier).push(
                const PostDetailEntry(
                  postId: 'p1',
                  siblingIds: ['p1'],
                  lat: 51.6,
                  lng: -0.2,
                ),
              );
          await tester.pump();

          expect(container.read(mapFocusProvider).lat, 51.6);
          expect(container.read(mapFocusProvider).lng, -0.2);
        },
      );
    });

    group('empty-map tap yield (docs/ux-guidelines.md §4)', () {
      testWidgets(
        'a bare-map tap at large on a free surface lands the sheet at medium',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container.read(panelStackProvider.notifier).push(const FriendsEntry());
          await tester.pumpAndSettle();
          expect(container.read(panelDetentProvider), PanelDetent.large);

          final onMapClick =
              tester.widget<MapLibreMap>(find.byType(MapLibreMap)).onMapClick;
          onMapClick!(const Point(0, 0), const LatLng(0, 0));
          await tester.pumpAndSettle();

          expect(container.read(panelDetentProvider), PanelDetent.medium);
        },
      );
    });

    group('drill-out via bare-map tap (docs/ux-guidelines.md §4)', () {
      testWidgets(
        'a bare-map tap while a ClusterEntry is on top pops one drill level',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container.read(panelStackProvider.notifier).push(
                const ClusterEntry(
                  seedId: 's1',
                  memberIds: ['a'],
                  lat: 51.5,
                  lng: -0.1,
                  seedLat: 51.5,
                  seedLng: -0.1,
                ),
              );
          await tester.pumpAndSettle();

          final onMapClick =
              tester.widget<MapLibreMap>(find.byType(MapLibreMap)).onMapClick;
          onMapClick!(const Point(0, 0), const LatLng(0, 0));
          await tester.pumpAndSettle();

          expect(container.read(panelStackProvider), isEmpty);
        },
      );
    });

    group('collapse transit clipping', () {
      testWidgets(
        'the draggable sheet clips its child at/below the medium-detent '
        'height (no RenderFlex overflow while collapsing)',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container.read(panelStackProvider.notifier).push(const FriendsEntry());
          await tester.pumpAndSettle();

          final sheet = find.byKey(const ValueKey('panel-sheet'));
          final overflowBox =
              find.descendant(of: sheet, matching: find.byType(OverflowBox));
          expect(overflowBox, findsOneWidget);
          expect(
            find.ancestor(of: overflowBox, matching: find.byType(ClipRect)),
            findsOneWidget,
          );
        },
      );
    });
  });
}
