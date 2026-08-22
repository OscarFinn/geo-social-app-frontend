import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:map_patina/map_patina.dart';
import 'package:map_patina/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/widgets/hold_adjust_control.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/posts/comments_provider.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';
import 'package:geo_social/features/posts/ui/post_compose_form.dart';
import 'package:geo_social/features/posts/ui/post_detail_panel.dart';
import 'package:geo_social/features/profile/drafts_provider.dart';
import 'package:geo_social/features/map/drill_focal_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/map_focus_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/compose_marker_preview.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_card.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay.dart';
import 'package:geo_social/features/social/friend_graph_provider.dart';
import 'package:geo_social/features/social/friend_request_view.dart';
import 'package:geo_social/features/social/relationship.dart';
import 'package:geo_social/features/social/user_card.dart';
import 'package:geo_social/features/social/user_profile.dart';
import 'package:geo_social/features/social/user_profile_provider.dart';

import '../../../support/fixtures.dart';
import '../../../support/pump_map_patina.dart';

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

/// Resolves with a fixed, real post list — for tests that need a genuinely
/// rendered [PostCard] (e.g. to drag its scrollable body), unlike
/// [_NullPagedPostsApi]'s permanent not-found spinner.
class _FakePagedPostsApi implements PagedPostsApi {
  _FakePagedPostsApi(this.posts);
  final List<Post> posts;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => (posts, const <String, PostStats>{});
}

/// [PostCard] watches `commentsProvider`, which fetches over the network on
/// build — fake it so a test rendering real post content never touches a
/// real socket.
class _FakeCommentsApi implements CommentsApi {
  @override
  Future<List<Comment>> getComments(String postId) async => [];
  @override
  Future<String> addComment(String postId, String body) async => '';
  @override
  Future<void> deleteComment(String commentId) async {}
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

/// Skips storage restore and HTTP — `build()` alone reports an already
/// authenticated user, for tests that drive a real publish/save-draft tap
/// past `requireAuth`.
class _AuthenticatedNotifier extends AuthNotifier {
  @override
  AuthState? build() => const AuthState(accessToken: 'tok', userId: 'me');
}

/// Empty drafts list — `publish()`'s edit-draft branch reads `draftsProvider`
/// to remove the published draft; this satisfies that read without a
/// network call.
class _FakeDraftsApi implements DraftsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getDrafts() async =>
      (<Post>[], <String, PostStats>{});
  @override
  Future<String> publishPost(String id) async => id;
  @override
  Future<void> deletePost(String id) async {}
}

/// Every create-post API seam `_onPublishFromCompose` reaches, so a real
/// publish tap through the UI completes without touching the network. [id]
/// is what the fake create/publish calls report back.
///
/// Untyped because `Override` isn't part of `flutter_riverpod`'s public
/// export surface — the list is only ever spread into a `ProviderContainer`
/// overrides literal, which infers the real type from context.
List<dynamic> _publishOverrides({String id = 'new-id'}) => [
  authProvider.overrideWith(_AuthenticatedNotifier.new),
  createPostFnProvider.overrideWithValue(
    ({
      required body,
      required lat,
      required lng,
      required visibility,
      required publish,
      postType = PostType.textOnly,
      imageKey,
    }) async => id,
  ),
  editPostFnProvider.overrideWithValue((draftId, {body, visibility}) async {}),
  publishPostFnProvider.overrideWithValue((draftId) async => id),
  resizeImageProvider.overrideWithValue((_) async => Uint8List(0)),
  requestUploadUrlProvider.overrideWithValue(
    ({required kind, required contentType, required contentLength}) async => (
      uploadUrl: 'https://r2.example.com/upload',
      key: 'posts/key.webp',
    ),
  ),
  putBytesProvider.overrideWithValue((url, bytes, contentType) async {}),
  draftsApiProvider.overrideWith((ref) => _FakeDraftsApi()),
];

// Returns a container with a fixed GPS position via the FAB seam and the
// stream. [pagedPostsApi]/[commentsApi], when given, replace the built-in
// null fakes — a test that needs a real, renderable post (e.g. to drag its
// scrollable body) supplies both, since a loaded [PostCard] watches comments
// too.
ProviderContainer _containerWithLocation(
  double lat,
  double lng, {
  PagedPostsApi? pagedPostsApi,
  CommentsApi? commentsApi,
  ImageProvider Function(SignedMedia media, MediaVariant variant)?
  imageResolver,
  // Untyped for the same reason as [_publishOverrides]: `Override` isn't
  // part of `flutter_riverpod`'s public export surface.
  List<dynamic> extraOverrides = const [],
}) {
  final c = ProviderContainer(
    overrides: [
      getCurrentPositionProvider.overrideWithValue(() async => _pos(lat, lng)),
      locationProvider.overrideWith((ref) => Stream.value(_pos(lat, lng))),
      mapApiProvider.overrideWithValue(_NullMapApi()),
      pagedPostsApiProvider.overrideWithValue(
        pagedPostsApi ?? _NullPagedPostsApi(),
      ),
      // A GPS stream value triggers a real sweep, which gates on a health probe
      // — fake it so the sweep never reaches a real socket in these tests.
      healthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
      ),
      // Pushing ProfileEntry with no auth override renders the "other user"
      // view (userId ''), which hits these seams — fake them so it never
      // reaches a real dio client.
      usersApiProvider.overrideWithValue(_NullUsersApi()),
      friendsApiProvider.overrideWithValue(_NullFriendsApi()),
      if (commentsApi != null)
        commentsApiProvider.overrideWithValue(commentsApi),
      if (imageResolver != null)
        postImageResolverProvider.overrideWithValue(imageResolver),
      ...extraOverrides,
    ],
  );
  addTearDown(c.dispose);
  return c;
}

/// Post detail's content detent derives its fraction from the screen width
///, so any test that pushes a [PostDetailEntry]
/// onto a real [MapScreen] needs a portrait-shaped surface — the default
/// flutter_test surface is landscape-shaped (800x600), which would make the
/// content fraction the *largest* of the four and violate
/// [DraggableScrollableSheet]'s ascending-snap-size invariant.
void _setPortraitViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Unmounts the tree within this test's own body -- flutter_test otherwise
/// defers that to the next test's setup -- and pumps past
/// [kFocalMarkerRestMs], settling any drill-focal debounce timer here
/// rather than tripping the next test's pending-timer check.
Future<void> _settleFocalDebounce(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: kFocalMarkerRestMs));
}

/// Same fixture bytes as post_card_test.dart — a decodable 1x1 PNG so
/// [MemoryImage] never touches the network.
const _kTransparentPixelBytes = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

ImageProvider _fakeImage(SignedMedia media, MediaVariant variant) =>
    MemoryImage(Uint8List.fromList(_kTransparentPixelBytes));

/// Disposes the widget tree and pumps so the compose form's deferred body-save
/// fires, leaving no zero-duration timer pending past the test. Call at the end
/// of any test that leaves a [PostComposeForm] mounted.
Future<void> _drainComposeForm(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 1));
}

/// Fakes path_provider's platform side so MapScreen's real (production)
/// cache-dir resolver runs unmodified under flutter_tester -- no plugin
/// implementation answers the platform channel there otherwise, which would
/// leave every pumped [MapScreen]'s [MapPatina] mount waiting on a Future
/// that never completes.
class _FakePathProviderPlatform extends PathProviderPlatform {
  @override
  Future<String?> getApplicationCachePath() async => Directory.systemTemp.path;
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
    PathProviderPlatform.instance = _FakePathProviderPlatform();
  });

  group('MapScreen', () {
    group('given the map screen is shown', () {
      testWidgets('when rendered, then the map widget is present', (
        tester,
      ) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
            ],
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();
        expect(find.byType(MapPatina), findsOneWidget);
      });

      testWidgets('when rendered, then the create-post FAB is present', (
        tester,
      ) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
            ],
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('fab-create')), findsOneWidget);
      });

      testWidgets('when rendered, then the profile FAB is present', (
        tester,
      ) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
            ],
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('fab-profile')), findsOneWidget);
      });

      testWidgets('when a panel entry is pushed, then the FABs are hidden', (
        tester,
      ) async {
        final container = ProviderContainer(
          overrides: [
          ],
        );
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
      });

      testWidgets(
        'when rendered, then the compass, zoom, pitch and recentre controls '
        'are present',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
              ],
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          expect(find.byKey(const Key('control-compass')), findsOneWidget);
          expect(find.byKey(const Key('control-zoom')), findsOneWidget);
          expect(find.byKey(const Key('control-pitch')), findsOneWidget);
          expect(find.byKey(const Key('fab-recentre')), findsOneWidget);
        },
      );

      testWidgets(
        'when a panel entry is pushed, then the compass, zoom, pitch and '
        'recentre controls are hidden',
        (tester) async {
          final container = ProviderContainer(
            overrides: [
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byKey(const Key('control-compass')), findsOneWidget);

          container
              .read(panelStackProvider.notifier)
              .push(const UserSearchEntry());
          await tester.pump();

          expect(find.byKey(const Key('control-compass')), findsNothing);
          expect(find.byKey(const Key('control-zoom')), findsNothing);
          expect(find.byKey(const Key('control-pitch')), findsNothing);
          expect(find.byKey(const Key('fab-recentre')), findsNothing);
        },
      );

      testWidgets(
        // Each tap handler reaches the camera through MapPatinaState.setCamera,
        // which no-ops with no live engine attached; this pins that all three
        // tap handlers stay safe when nothing is attached.
        'when the compass, zoom or pitch control is tapped, then the split '
        'camera methods run without an engine attached',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
              ],
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          await tester.tap(find.byKey(const Key('control-compass')));
          await tester.pump();
          await tester.tap(find.byKey(const Key('control-zoom')));
          await tester.pump();
          await tester.tap(find.byKey(const Key('control-pitch')));
          await tester.pump();
        },
      );

      testWidgets(
        'when the pitch control is long-pressed past the threshold and '
        'dragged, then the rail appears at the configured size and drag '
        'completes cleanly; release hides it',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
              ],
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          final gesture = await tester.startGesture(
            tester.getCenter(find.byKey(const Key('control-pitch'))),
          );
          await tester.pump(
            kLongPressTimeout + const Duration(milliseconds: 20),
          );

          expect(find.byKey(const Key('hold-adjust-rail')), findsOneWidget);
          // Pins the real tree too, not just the isolated widget suite — a
          // fullscreen rail would have shipped invisibly past that suite if
          // this screen's own wiring diverged from it.
          expect(
            tester.getSize(find.byKey(const Key('hold-adjust-rail'))),
            const Size(
              kHoldAdjustDefaultRailWidth,
              kHoldAdjustDefaultRailLength,
            ),
          );

          // Production shows no readout/zone-label pills (debug-only, see
          // HoldAdjustControl.showReadout/showZoneLabel) — the actual value
          // stream is covered exhaustively at the widget-suite level; this
          // just confirms dragging through the real tree doesn't crash.
          await gesture.moveBy(const Offset(0, -40));
          await tester.pump();

          await gesture.up();
          await tester.pump();

          expect(find.byKey(const Key('hold-adjust-rail')), findsNothing);
        },
      );

      testWidgets(
        // Its range is clamped where the compass's is unbounded, so its rail
        // draws end stops the other two never hit.
        'when the zoom control is long-pressed past the threshold and '
        'dragged, then the rail appears at the configured size and drag '
        'completes cleanly; release hides it',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
              ],
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          final gesture = await tester.startGesture(
            tester.getCenter(find.byKey(const Key('control-zoom'))),
          );
          await tester.pump(
            kLongPressTimeout + const Duration(milliseconds: 20),
          );

          expect(find.byKey(const Key('hold-adjust-rail')), findsOneWidget);
          expect(
            tester.getSize(find.byKey(const Key('hold-adjust-rail'))),
            const Size(
              kHoldAdjustDefaultRailWidth,
              kHoldAdjustDefaultRailLength,
            ),
          );

          await gesture.moveBy(const Offset(0, -40));
          await tester.pump();

          await gesture.up();
          await tester.pump();

          expect(find.byKey(const Key('hold-adjust-rail')), findsNothing);
        },
      );

      testWidgets(
        // Point deliberately away from the ~22px icon glyph centred in the
        // 40px button box (near the box's corner instead) — before the
        // hit-area fix, only the icon's own render object claimed hits, so
        // a press here landed on nothing and the long press never engaged.
        'when long-pressed near the edge of the compass button, not the '
        'icon glyph, then hold still engages',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
              ],
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          final edgePoint =
              tester.getTopLeft(find.byKey(const Key('control-compass'))) +
              const Offset(3, 3);

          final gesture = await tester.startGesture(edgePoint);
          await tester.pump(
            kLongPressTimeout + const Duration(milliseconds: 20),
          );

          expect(find.byKey(const Key('hold-adjust-rail')), findsOneWidget);

          await gesture.up();
          await tester.pump();
        },
      );

      testWidgets('the compose Done control is reachable in the real panel and '
          'dismisses the keyboard', (tester) async {
        tester.view
          ..physicalSize = const Size(400, 900)
          ..devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer(
          overrides: [
          ],
        );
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

        // Idle renders no TextField at all — tap the collapsed caption box
        // first to enter editing.
        await tester.tap(find.byKey(const Key('compose-caption-box')));
        await tester.pump();

        // hitTestable proves the control actually receives pointers where it
        // sits in the real panel, not merely that it exists in the tree.
        expect(find.text('Done').hitTestable(), findsOneWidget);
        final rect = tester.getRect(find.text('Done'));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(900));

        await tester.tap(find.text('Done'));
        await tester.pump();

        // Dismissing returns to idle, which renders no TextField/EditableText
        // at all — its absence here is the dismissal.
        expect(
          find.descendant(
            of: find.byType(PostComposeForm),
            matching: find.byType(EditableText),
          ),
          findsNothing,
        );
        expect(find.byKey(const Key('compose-caption-box')), findsOneWidget);
        await _drainComposeForm(tester);
      });
    });

    /// Opens pin placement the way the app does: attach a live engine (the
    /// FAB refuses without a pose to snapshot), tap the FAB, and pump through
    /// the placement camera's ease — the pin, ring and options bar only mount
    /// once that settles.
    Future<void> openPinPlacement(WidgetTester tester) async {
      await attachMapPatinaEngine(tester);
      await tester.tap(find.byKey(const Key('fab-create')));
      await tester.pumpAndSettle();
    }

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

          await openPinPlacement(tester);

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
          final container = ProviderContainer(
            overrides: [
              // One-shot seam throws (e.g. plugin not available).
              getCurrentPositionProvider.overrideWithValue(
                () async => throw Exception('no gps'),
              ),
              // Ambient stream empty → no last-known fallback.
              locationProvider.overrideWith((ref) => const Stream.empty()),
            ],
          );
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

      testWidgets('FABs are hidden while the create-post surface is active', (
        tester,
      ) async {
        final container = ProviderContainer(
          overrides: [
          ],
        );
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
      });

      testWidgets('pin overlay takes drags once placement is open', (
        tester,
      ) async {
        final container = _containerWithLocation(51.5, -0.1);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('pin-overlay')), findsNothing);

        await openPinPlacement(tester);

        final gd = tester.widget<GestureDetector>(
          find.byKey(const Key('pin-overlay')),
        );
        expect(gd.onPanUpdate, isNotNull);
      });

      testWidgets('Cancel exits the surface and hides the overlay', (
        tester,
      ) async {
        final container = _containerWithLocation(51.5, -0.1);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();

        await openPinPlacement(tester);
        expect(find.byKey(const Key('pin-cancel')), findsOneWidget);

        await tester.tap(find.byKey(const Key('pin-cancel')));
        await tester.pump();

        expect(container.read(createPostProvider).active, isFalse);
        expect(find.byKey(const Key('pin-overlay')), findsNothing);
      });

      testWidgets('Create post button opens the compose panel', (tester) async {
        final container = _containerWithLocation(51.5, -0.1);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();

        await openPinPlacement(tester);

        await tester.tap(find.byKey(const Key('pin-create-post')));
        await tester.pump();

        expect(container.read(panelStackProvider), const [CreatePostEntry()]);
        await _drainComposeForm(tester);
      });

      /// The pin icon's screen centre. It sits at a fixed offset from the
      /// coordinate the pin actually represents (the icon's tip, not its
      /// middle), so tests compare it against its own starting position
      /// rather than restating that offset.
      Offset pinCentre(WidgetTester tester) =>
          tester.getCenter(find.byIcon(Icons.location_on));

      /// The placement circle's radius, read off the rendered ring so the
      /// ring margin isn't restated here.
      double ringRadius(WidgetTester tester) =>
          tester.getRect(find.byKey(const Key('pin-ring'))).width / 2;

      /// Drags the placement overlay by [by], as one gesture.
      Future<void> nudgePin(WidgetTester tester, Offset by) async {
        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('pin-overlay'))),
        );
        await tester.pump();
        // Split into steps: the recogniser only claims the gesture once
        // movement clears pan slop, and everything before that is discarded.
        const steps = 8;
        for (var i = 0; i < steps; i++) {
          await gesture.moveBy(by / steps.toDouble());
          await tester.pump();
        }
        await gesture.up();
        await tester.pump();
      }

      Future<Offset> openPlacementAt(
        WidgetTester tester,
        ProviderContainer container,
      ) async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();
        await openPinPlacement(tester);
        return pinCentre(tester);
      }

      testWidgets('the pin starts at the centre of the circle', (tester) async {
        final container = _containerWithLocation(51.5, -0.1);
        final origin = await openPlacementAt(tester, container);

        final ring = tester.getRect(find.byKey(const Key('pin-ring')));
        expect(origin.dx, closeTo(ring.center.dx, 0.01));
      });

      testWidgets(
        'a drag past the circle leaves the pin on the boundary, not outside',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          final origin = await openPlacementAt(tester, container);
          final radius = ringRadius(tester);

          // Well past the wall in both axes, from a single gesture.
          await nudgePin(tester, Offset(radius * 3, radius * 3));

          expect((pinCentre(tester) - origin).distance, closeTo(radius, 1.0));
        },
      );

      testWidgets(
        // The no-banking rule: clamping a running unclamped offset instead of
        // the stored one would leave the pin still until the finger had
        // retraced the whole overshoot — here, four radii of it.
        'after overshooting the wall, a drag back inward moves the pin '
        'immediately',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          final origin = await openPlacementAt(tester, container);
          final radius = ringRadius(tester);

          await nudgePin(tester, Offset(radius * 4, 0));
          final atWall = pinCentre(tester) - origin;
          expect(atWall.dx, closeTo(radius, 1.0));

          await nudgePin(tester, Offset(-radius / 2, 0));
          final afterReturn = pinCentre(tester) - origin;

          // Banking would leave this at the wall. Slop eats part of the
          // commanded distance, so the assertion is on real inward travel
          // rather than an exact landing point.
          expect(afterReturn.dx, lessThan(atWall.dx - radius / 4));
        },
      );

      testWidgets(
        'a drag along the wall slides the pin around the circle rather than '
        'parking it at one point',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          final origin = await openPlacementAt(tester, container);
          final radius = ringRadius(tester);

          await nudgePin(tester, Offset(radius * 4, 0)); // pinned due east
          final atWall = pinCentre(tester) - origin;

          // Straight down from there is tangential to the circle at that point.
          await nudgePin(tester, Offset(0, radius));
          final slid = pinCentre(tester) - origin;

          expect(slid.dy, greaterThan(atWall.dy + radius / 4));
          expect(slid.distance, closeTo(radius, 1.0));
        },
      );

      testWidgets(
        // Adjust-pin runs its camera write from inside a ref.listen callback,
        // so this also pins that the rebuild it triggers there is legal.
        'adjust-pin returns the camera to the placement framing and re-arms '
        'the settle gate',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          final bindings = RecordingMapBindings();
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await attachMapPatinaEngine(tester, bindings: bindings);
          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('pin-create-post')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('pin-overlay')), findsNothing);
          bindings.calls.clear();

          // What _onAdjustPin does: pop the compose panel without cancelling
          // the surface.
          container.read(panelStackProvider.notifier).pop();
          await tester.pumpAndSettle();

          final write = bindings.calls.lastWhere(
            (c) => c.method == 'mapSetCamera',
          );
          expect(write.args['pitch'], 0);
          expect(write.args['lat'], closeTo(51.5, 1e-6));
          expect(find.byKey(const Key('pin-overlay')), findsOneWidget);
          await _drainComposeForm(tester);
        },
      );

      testWidgets('pin overlay is gone once the compose panel is open', (
        tester,
      ) async {
        final container = ProviderContainer(
          overrides: [
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        container.read(createPostProvider.notifier).beginCreate();
        container
            .read(panelStackProvider.notifier)
            .push(const CreatePostEntry());
        await tester.pump();

        expect(find.byKey(const Key('pin-overlay')), findsNothing);
        await _drainComposeForm(tester);
      });
    });

    group('compose sheet drag-to-dismiss', () {
      testWidgets(
        'dragging an edit-draft compose panel to dismiss exits the surface '
        'without resuming pin placement',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          final bindings = RecordingMapBindings();
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await attachMapPatinaEngine(tester, bindings: bindings);

          final draft = buildPost(id: 'd1');
          container
              .read(panelStackProvider.notifier)
              .push(CreatePostEntry(draft: draft));
          await tester.pumpAndSettle();
          expect(container.read(createPostProvider).active, isTrue);
          bindings.calls.clear();

          await tester.drag(
            find.byKey(const Key('compose-caption-box')),
            const Offset(0, 900),
          );
          await tester.pumpAndSettle();

          expect(container.read(createPostProvider).active, isFalse);
          expect(container.read(panelStackProvider), isEmpty);
          expect(find.byKey(const Key('pin-overlay')), findsNothing);
          // Pins that dismissal never triggers the placement return — no
          // camera write toward anchors an edit-draft never sets.
          expect(
            bindings.calls.where((c) => c.method == 'mapSetCamera'),
            isEmpty,
          );
        },
      );

      testWidgets(
        'dragging a fresh compose panel to dismiss resumes pin placement',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await attachMapPatinaEngine(tester);
          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('pin-create-post')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('pin-overlay')), findsNothing);

          await tester.drag(
            find.byKey(const Key('compose-caption-box')),
            const Offset(0, 900),
          );
          await tester.pumpAndSettle();

          expect(container.read(createPostProvider).active, isTrue);
          expect(container.read(panelStackProvider), isEmpty);
          expect(find.byKey(const Key('pin-overlay')), findsOneWidget);
        },
      );
    });

    group('optimistic publish point postType', () {
      // The publish landing pushes a PostDetailEntry for the id it just
      // published, in content mode — that needs a real post to resolve
      // (else the panel spins forever) and a portrait surface for its
      // width-derived medium fraction to stay a valid snap size.
      testWidgets(
        'publishing a fresh, photo-less compose inserts a textOnly point',
        (tester) async {
          _setPortraitViewport(tester);
          final container = _containerWithLocation(
            51.5,
            -0.1,
            extraOverrides: _publishOverrides(id: 'new-id'),
            pagedPostsApi: _FakePagedPostsApi([buildPost(id: 'new-id')]),
            commentsApi: _FakeCommentsApi(),
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await attachMapPatinaEngine(tester);
          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('pin-create-post')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('compose-caption-box')));
          await tester.pump();
          await tester.enterText(find.byType(TextField), 'hello');
          await tester.pump();
          await tester.tap(find.byKey(const Key('compose-caption-done')));
          await tester.pump();

          await tester.tap(find.widgetWithText(ElevatedButton, 'Publish'));
          await tester.pumpAndSettle();

          final near = container.read(mapDataProvider).near;
          final idx = near.ids.indexOf('new-id');
          expect(idx, isNonNegative);
          expect(near.postType(idx), PostType.textOnly);
        },
      );

      testWidgets(
        'publishing a fresh compose with a local photo inserts a camera '
        'point',
        (tester) async {
          _setPortraitViewport(tester);
          final container = _containerWithLocation(
            51.5,
            -0.1,
            extraOverrides: _publishOverrides(id: 'new-id'),
            pagedPostsApi: _FakePagedPostsApi([buildPost(id: 'new-id')]),
            commentsApi: _FakeCommentsApi(),
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await attachMapPatinaEngine(tester);
          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();
          container.read(createPostProvider.notifier).setPhoto(XFile('img.jpg'));

          await tester.tap(find.byKey(const Key('pin-create-post')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('compose-caption-box')));
          await tester.pump();
          await tester.enterText(find.byType(TextField), 'hello');
          await tester.pump();
          await tester.tap(find.byKey(const Key('compose-caption-done')));
          await tester.pump();

          await tester.tap(find.widgetWithText(ElevatedButton, 'Publish'));
          await tester.pumpAndSettle();

          final near = container.read(mapDataProvider).near;
          final idx = near.ids.indexOf('new-id');
          expect(idx, isNonNegative);
          expect(near.postType(idx), PostType.camera);
        },
      );

      testWidgets(
        'publishing an edit-draft with an existing, uncleared image inserts '
        'a camera point',
        (tester) async {
          _setPortraitViewport(tester);
          final draft = buildPost(id: 'draft1', image: media('posts/old.webp'));
          final container = _containerWithLocation(
            51.5,
            -0.1,
            extraOverrides: _publishOverrides(),
            pagedPostsApi: _FakePagedPostsApi([draft]),
            commentsApi: _FakeCommentsApi(),
            imageResolver: _fakeImage,
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await attachMapPatinaEngine(tester);

          container
              .read(panelStackProvider.notifier)
              .push(CreatePostEntry(draft: draft));
          await tester.pumpAndSettle();

          await tester.tap(find.widgetWithText(ElevatedButton, 'Publish'));
          await tester.pumpAndSettle();

          final near = container.read(mapDataProvider).near;
          final idx = near.ids.indexOf('draft1');
          expect(idx, isNonNegative);
          expect(near.postType(idx), PostType.camera);
        },
      );
    });

    group('pop-refocus', () {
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

          container
              .read(panelStackProvider.notifier)
              .push(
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

          container
              .read(panelStackProvider.notifier)
              .push(const ProfileEntry());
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

          container
              .read(panelStackProvider.notifier)
              .push(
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

          container
              .read(panelStackProvider.notifier)
              .push(const ProfileEntry());
          await tester.pump();
          expect(container.read(mapFocusProvider).extentMetres, isNull);

          container.read(panelStackProvider.notifier).pop();
          await tester.pump();

          expect(container.read(mapFocusProvider).extentMetres, 120);
        },
      );

      testWidgets('popping the last panel entry clears map focus', (
        tester,
      ) async {
        final container = _containerWithLocation(51.5, -0.1);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();

        container
            .read(panelStackProvider.notifier)
            .push(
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

    group('post-detail focus', () {
      testWidgets(
        'pushing a PostDetailEntry applies its lat/lng as map focus',
        (tester) async {
          _setPortraitViewport(tester);
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container
              .read(panelStackProvider.notifier)
              .push(
                const PostDetailEntry(
                  hasPhoto: false,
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

    group(
      'post-detail pop preserves the last-viewed post for list scroll-restore',
      () {
        testWidgets(
          'popping from post detail back to its cluster preserves the '
          'last-viewed post id as mapFocus.primaryId',
          (tester) async {
            final container = _containerWithLocation(51.5, -0.1);
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: const MaterialApp(home: MapScreen()),
              ),
            );
            await tester.pump();

            container
                .read(panelStackProvider.notifier)
                .push(
                  const ClusterEntry(
                    seedId: 's1',
                    memberIds: ['a', 'b'],
                    lat: 51.5,
                    lng: -0.1,
                    seedLat: 51.5,
                    seedLng: -0.1,
                  ),
                );
            await tester.pump();
            container
                .read(panelStackProvider.notifier)
                .push(
                  const PostDetailEntry(
                    hasPhoto: false,
                    postId: 'b',
                    siblingIds: ['a', 'b'],
                    lat: 51.5,
                    lng: -0.1,
                  ),
                );
            await tester.pump();
            expect(container.read(mapFocusProvider).primaryId, 'b');

            container.read(panelStackProvider.notifier).pop();
            await tester.pump();

            expect(container.read(mapFocusProvider).primaryId, 'b');
            await _settleFocalDebounce(tester);
          },
        );

        testWidgets(
          'a fresh drill into an unrelated cluster does not inherit a stale '
          'post id from an earlier detail view',
          (tester) async {
            final container = _containerWithLocation(51.5, -0.1);
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: const MaterialApp(home: MapScreen()),
              ),
            );
            await tester.pump();

            container
                .read(panelStackProvider.notifier)
                .push(
                  const ClusterEntry(
                    seedId: 's1',
                    memberIds: ['a'],
                    lat: 51.5,
                    lng: -0.1,
                    seedLat: 51.5,
                    seedLng: -0.1,
                  ),
                );
            await tester.pump();
            container
                .read(panelStackProvider.notifier)
                .push(
                  const PostDetailEntry(
                    hasPhoto: false,
                    postId: 'a',
                    siblingIds: ['a'],
                    lat: 51.5,
                    lng: -0.1,
                  ),
                );
            await tester.pump();
            container.read(panelStackProvider.notifier).collapse();
            await tester.pump();

            container
                .read(panelStackProvider.notifier)
                .push(
                  const ClusterEntry(
                    seedId: 's2',
                    memberIds: ['c'],
                    lat: 51.5,
                    lng: -0.1,
                    seedLat: 51.6,
                    seedLng: -0.2,
                  ),
                );
            await tester.pump();

            expect(container.read(mapFocusProvider).primaryId, isNull);
            await _settleFocalDebounce(tester);
          },
        );
      },
    );

    group('empty-map tap yield', () {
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

          container
              .read(panelStackProvider.notifier)
              .push(const FriendsEntry());
          await tester.pumpAndSettle();
          expect(container.read(panelDetentProvider), PanelDetent.large);

          await attachMapPatinaEngine(tester);
          final onTap = tester.widget<MapPatina>(find.byType(MapPatina)).onTap;
          onTap!(Offset.zero);
          await tester.pumpAndSettle();

          expect(container.read(panelDetentProvider), PanelDetent.medium);
        },
      );

      testWidgets(
        'a bare-map tap at large on post detail lands at medium, the same '
        'detent every other entry yields to',
        (tester) async {
          _setPortraitViewport(tester);
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container
              .read(panelStackProvider.notifier)
              .push(
                const PostDetailEntry(
                  hasPhoto: false,
                  postId: 'p1',
                  siblingIds: ['p1'],
                  lat: 51.5,
                  lng: -0.1,
                ),
              );
          // Bounded pumps only: with no matching post loaded, the panel body
          // is a permanent "not found" spinner that pumpAndSettle can never
          // settle over. 250ms covers the push's own settle animation.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          expect(container.read(panelDetentProvider), PanelDetent.large);

          await attachMapPatinaEngine(tester);
          final onTap = tester.widget<MapPatina>(find.byType(MapPatina)).onTap;
          onTap!(Offset.zero);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          expect(container.read(panelDetentProvider), PanelDetent.medium);
        },
      );
    });

    group('swipe below medium collapses the stack', () {
      testWidgets(
        'dragging a loaded post-detail panel down past medium collapses to browse',
        (tester) async {
          _setPortraitViewport(tester);
          final post = buildPost(id: 'p1', body: 'swipe body');
          final container = _containerWithLocation(
            51.5,
            -0.1,
            pagedPostsApi: _FakePagedPostsApi([post]),
            commentsApi: _FakeCommentsApi(),
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container
              .read(panelStackProvider.notifier)
              .push(
                const PostDetailEntry(
                  hasPhoto: false,
                  postId: 'p1',
                  siblingIds: ['p1'],
                  lat: 51.5,
                  lng: -0.1,
                ),
              );
          await tester.pumpAndSettle();
          expect(find.text('swipe body'), findsOneWidget);

          // A single large downward drag on the card body: the scroll-edge
          // handoff hands it to the sheet, taking it well past medium and
          // through the sheet's true minChildSize.
          await tester.drag(find.text('swipe body'), const Offset(0, 900));
          await tester.pumpAndSettle();

          expect(container.read(panelStackProvider), isEmpty);
        },
      );
    });

    group("medium's content-mode fraction is per-entry", () {
      Future<double> pumpAndMeasureContentHeight(
        WidgetTester tester, {
        required bool hasPhoto,
      }) async {
        _setPortraitViewport(tester);
        final post = buildPost(
          id: 'p1',
          body: 'short body',
          image: hasPhoto ? media('posts/a.jpg') : null,
        );
        final container = _containerWithLocation(
          51.5,
          -0.1,
          pagedPostsApi: _FakePagedPostsApi([post]),
          commentsApi: _FakeCommentsApi(),
          imageResolver: hasPhoto ? _fakeImage : null,
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();

        container
            .read(panelStackProvider.notifier)
            .push(
              PostDetailEntry(
                hasPhoto: hasPhoto,
                postId: 'p1',
                siblingIds: const ['p1'],
                lat: 51.5,
                lng: -0.1,
              ),
            );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Same yield mechanism the existing "lands at medium" test above
        // uses: large has no live map gestures for an anchored surface, so
        // a bare tap steps the sheet down. Mode defaults to content on a
        // fresh paging session, so medium's fraction here is the dynamic
        // content-mode window this group is testing.
        await attachMapPatinaEngine(tester);
        final onTap = tester.widget<MapPatina>(find.byType(MapPatina)).onTap;
        onTap!(Offset.zero);
        await tester.pumpAndSettle();
        expect(container.read(panelDetentProvider), PanelDetent.medium);

        return tester.getSize(find.byType(PostDetailPanel)).height;
      }

      testWidgets('a photo post opens the width-derived content window', (
        tester,
      ) async {
        final photoHeight = await pumpAndMeasureContentHeight(
          tester,
          hasPhoto: true,
        );
        // screenWidth(390) * contentAspect(1.0), independent of screenHeight.
        expect(photoHeight, closeTo(390, 1));
      });

      testWidgets('a text post opens a window well short of the photo window', (
        tester,
      ) async {
        final textHeight = await pumpAndMeasureContentHeight(
          tester,
          hasPhoto: false,
        );
        // Well below the photo window's ~390px — proves the text branch,
        // not merely a slightly different photo-window computation.
        expect(textHeight, lessThan(250));
      });

      testWidgets('paging from a photo post to a text sibling while settled at '
          'medium (content mode) re-animates the sheet to the new fraction', (
        tester,
      ) async {
        _setPortraitViewport(tester);
        final photoPost = buildPost(id: 'p1', image: media('posts/a.jpg'));
        final textPost = buildPost(id: 'p2', body: 'short body');
        final container = _containerWithLocation(
          51.5,
          -0.1,
          pagedPostsApi: _FakePagedPostsApi([photoPost, textPost]),
          commentsApi: _FakeCommentsApi(),
          imageResolver: _fakeImage,
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();

        container
            .read(panelStackProvider.notifier)
            .push(
              const PostDetailEntry(
                hasPhoto: true,
                postId: 'p1',
                siblingIds: ['p1', 'p2'],
                lat: 51.5,
                lng: -0.1,
              ),
            );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        await attachMapPatinaEngine(tester);
        final onTap = tester.widget<MapPatina>(find.byType(MapPatina)).onTap;
        onTap!(Offset.zero);
        await tester.pumpAndSettle();
        expect(container.read(panelDetentProvider), PanelDetent.medium);

        final photoHeight = tester.getSize(find.byType(PostDetailPanel)).height;

        // Paging is replaceTop, not push — the length-keyed focus listener
        // never fires for it, so re-animating the sheet needs its own path.
        await tester.fling(
          find.byKey(const Key('content-card-tap-area')),
          const Offset(-300, 0),
          1000,
        );
        await tester.pumpAndSettle();

        final top = container.read(panelStackProvider).last as PostDetailEntry;
        expect(top.postId, 'p2');

        final textHeight = tester.getSize(find.byType(PostDetailPanel)).height;
        expect(textHeight, lessThan(photoHeight));
      });
    });

    group('content-mode action bar requests a detent', () {
      testWidgets(
        'a pending panelDetentRequestProvider bid animates the sheet, '
        'settles it, and clears the request',
        (tester) async {
          _setPortraitViewport(tester);
          final post = buildPost(id: 'p1', body: 'short body');
          final container = _containerWithLocation(
            51.5,
            -0.1,
            pagedPostsApi: _FakePagedPostsApi([post]),
            commentsApi: _FakeCommentsApi(),
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container
              .read(panelStackProvider.notifier)
              .push(
                const PostDetailEntry(
                  hasPhoto: false,
                  postId: 'p1',
                  siblingIds: ['p1'],
                  lat: 51.5,
                  lng: -0.1,
                ),
              );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          expect(container.read(panelDetentProvider), PanelDetent.large);

          container
              .read(panelDetentRequestProvider.notifier)
              .request(PanelDetent.medium);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          expect(container.read(panelDetentProvider), PanelDetent.medium);
          expect(container.read(panelDetentRequestProvider), isNull);
        },
      );

      testWidgets(
        'a request for a detent the top entry does not support clamps to '
        'the nearest one it does',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          // AuthGateEntry supports [medium] only — the shrunk enum leaves it
          // as one of the few entries with a genuinely restricted set.
          container
              .read(panelStackProvider.notifier)
              .push(const AuthGateEntry(reason: 'vote'));
          await tester.pumpAndSettle();
          expect(container.read(panelDetentProvider), PanelDetent.medium);

          container
              .read(panelDetentRequestProvider.notifier)
              .request(PanelDetent.large);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          expect(container.read(panelDetentProvider), PanelDetent.medium);
        },
      );
    });

    group('drill-out via bare-map tap', () {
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

          container
              .read(panelStackProvider.notifier)
              .push(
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

          // A ClusterEntry is AnchorMode.scene, which locks map gestures at
          // every detent — director.locked is true here, so in production
          // this tap reaches _onMapPatinaTap via build()'s outer
          // GestureDetector rather than MapPatina's own onTap (see that
          // wrapper's doc). This seam still fires the callback directly:
          // it exercises the dispatch, not the gesture-delivery path.
          await attachMapPatinaEngine(tester);
          final onTap = tester.widget<MapPatina>(find.byType(MapPatina)).onTap;
          onTap!(Offset.zero);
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

          container
              .read(panelStackProvider.notifier)
              .push(const FriendsEntry());
          await tester.pumpAndSettle();

          final sheet = find.byKey(const ValueKey('panel-sheet'));
          final overflowBox = find.descendant(
            of: sheet,
            matching: find.byType(OverflowBox),
          );
          expect(overflowBox, findsOneWidget);
          expect(
            find.ancestor(of: overflowBox, matching: find.byType(ClipRect)),
            findsOneWidget,
          );
        },
      );
    });

    group('comment input survives the keyboard opening', () {
      // Body long enough that the keyboard-shrunk viewport loses the comments
      // divider while the unshrunk one keeps it.
      Future<ProviderContainer> pushAtLargeWithCommentInputVisible(
        WidgetTester tester,
      ) async {
        _setPortraitViewport(tester);
        final post = buildPost(
          id: 'p1',
          body: List.generate(18, (i) => 'long post body line $i').join('\n'),
        );
        final container = _containerWithLocation(
          51.5,
          -0.1,
          pagedPostsApi: _FakePagedPostsApi([post]),
          commentsApi: _FakeCommentsApi(),
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();

        container
            .read(panelStackProvider.notifier)
            .push(
              const PostDetailEntry(
                hasPhoto: false,
                postId: 'p1',
                siblingIds: ['p1'],
                lat: 51.5,
                lng: -0.1,
              ),
            );
        await tester.pumpAndSettle();

        expect(container.read(panelDetentProvider), PanelDetent.large);
        expect(find.byKey(const Key('comment-input-bar')), findsOneWidget);
        return container;
      }

      testWidgets(
        'focusing the comment input keeps it mounted and focused once the '
        'keyboard resizes the sheet',
        (tester) async {
          final container = await pushAtLargeWithCommentInputVisible(tester);

          await tester.tap(find.byType(TextField));
          await tester.pump();
          final focusedNode = FocusManager.instance.primaryFocus;
          expect(focusedNode, isNotNull);
          expect(focusedNode!.hasFocus, isTrue);

          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          addTearDown(tester.view.resetViewInsets);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pump(const Duration(milliseconds: 250));

          // Detent and yield untouched — pinned against regressions.
          expect(container.read(panelDetentProvider), PanelDetent.large);
          expect(find.byKey(const Key('comment-input-bar')), findsOneWidget);
          expect(FocusManager.instance.primaryFocus, same(focusedNode));
        },
      );

      testWidgets(
        'dismissing the keyboard resumes normal comment-input visibility '
        'tracking (a scroll away from comments still hides it)',
        (tester) async {
          await pushAtLargeWithCommentInputVisible(tester);

          await tester.tap(find.byType(TextField));
          await tester.pump();
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          addTearDown(tester.view.resetViewInsets);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('comment-input-bar')), findsOneWidget);

          tester.view.viewInsets = FakeViewPadding.zero;
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('comment-input-bar')), findsOneWidget);

          // The gate only pauses the recompute — scroll-out still hides the bar.
          await tester.drag(find.byType(ListView), const Offset(0, 400));
          await tester.pump();
          await tester.pump();
          expect(find.byKey(const Key('comment-input-bar')), findsNothing);
        },
      );
    });

    group('post stepper invariant', () {
      // The stepper's programmatic scroll must never trip the sheet's own
      // scroll-drag coupling — it moves the list only, at any detent.
      Future<ProviderContainer> pushClusterAtDetent(
        WidgetTester tester,
        PanelDetent detent,
      ) async {
        _setPortraitViewport(tester);
        final posts = [
          buildPost(id: 'p1', body: 'first'),
          buildPost(id: 'p2', body: 'second'),
          buildPost(id: 'p3', body: 'third'),
        ];
        final container = _containerWithLocation(
          51.5,
          -0.1,
          pagedPostsApi: _FakePagedPostsApi(posts),
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();

        container
            .read(panelStackProvider.notifier)
            .push(
              const ClusterEntry(
                seedId: 's',
                memberIds: ['p1', 'p2', 'p3'],
                lat: 51.5,
                lng: -0.1,
                seedLat: 51.5,
                seedLng: -0.1,
              ),
            );
        await tester.pumpAndSettle();
        expect(container.read(panelDetentProvider), PanelDetent.medium);

        if (detent == PanelDetent.large) {
          container
              .read(panelDetentRequestProvider.notifier)
              .request(PanelDetent.large);
          await tester.pumpAndSettle();
          expect(container.read(panelDetentProvider), PanelDetent.large);
        }
        return container;
      }

      testWidgets('a step at medium leaves the detent at medium', (
        tester,
      ) async {
        final container = await pushClusterAtDetent(
          tester,
          PanelDetent.medium,
        );

        await tester.tap(find.byKey(const Key('post-stepper')));
        await tester.pumpAndSettle();

        expect(container.read(panelDetentProvider), PanelDetent.medium);
        await _settleFocalDebounce(tester);
      });

      testWidgets('a step at large leaves the detent at large', (
        tester,
      ) async {
        final container = await pushClusterAtDetent(
          tester,
          PanelDetent.large,
        );

        await tester.tap(find.byKey(const Key('post-stepper')));
        await tester.pumpAndSettle();

        expect(container.read(panelDetentProvider), PanelDetent.large);
        await _settleFocalDebounce(tester);
      });
    });

    group('pull tab drag', () {
      testWidgets(
        'reaches medium from a mid-list large-detent scroll position and '
        'snaps',
        (tester) async {
          _setPortraitViewport(tester);
          final posts = List.generate(
            20,
            (i) => buildPost(id: 'p$i', body: 'body $i'),
          );
          final container = _containerWithLocation(
            51.5,
            -0.1,
            pagedPostsApi: _FakePagedPostsApi(posts),
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();

          container
              .read(panelStackProvider.notifier)
              .push(
                ClusterEntry(
                  seedId: 's',
                  memberIds: [for (final p in posts) p.id],
                  lat: 51.5,
                  lng: -0.1,
                  seedLat: 51.5,
                  seedLng: -0.1,
                ),
              );
          await tester.pumpAndSettle();

          container
              .read(panelDetentRequestProvider.notifier)
              .request(PanelDetent.large);
          await tester.pumpAndSettle();
          expect(container.read(panelDetentProvider), PanelDetent.large);

          // Scroll the list well away from its top — today's only way down
          // from large is scrolling back to the top first, then pulling.
          await tester.drag(find.byType(ListView), const Offset(0, -300));
          await tester.pump();
          final listController = tester
              .widget<ListView>(find.byType(ListView))
              .controller!;
          final scrollOffsetBeforeTabDrag = listController.offset;
          expect(scrollOffsetBeforeTabDrag, greaterThan(0));

          // Drag the pull tab itself, not the list — this is the tab's whole
          // purpose: it drives the sheet from any list scroll position.
          await tester.drag(
            find.byKey(const Key('panel-grabber')),
            const Offset(0, 300),
          );
          await tester.pumpAndSettle();

          expect(container.read(panelDetentProvider), PanelDetent.medium);
          // The list's own scroll position is untouched by the tab drag —
          // only the sheet's detent moved.
          expect(listController.offset, scrollOffsetBeforeTabDrag);
          await _settleFocalDebounce(tester);
        },
      );
    });

    group('compose marker preview', () {
      Finder previewCardFinder() => find.descendant(
        of: find.byType(ComposeMarkerPreview),
        matching: find.byType(MarkerCard),
      );

      testWidgets(
        'shows the marker at the pin once the camera settles after compose '
        'opens',
        (tester) async {
          final container = _containerWithLocation(51.5, -0.1);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await attachMapPatinaEngine(tester);
          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();

          expect(find.byType(ComposeMarkerPreview), findsNothing);

          await tester.tap(find.byKey(const Key('pin-create-post')));
          await tester.pumpAndSettle();

          expect(previewCardFinder(), findsOneWidget);
          await _drainComposeForm(tester);
        },
      );

      testWidgets('mounts outside the MarkerOverlay content-opacity fade', (
        tester,
      ) async {
        final container = _containerWithLocation(51.5, -0.1);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();
        await attachMapPatinaEngine(tester);
        await tester.tap(find.byKey(const Key('fab-create')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pin-create-post')));
        await tester.pumpAndSettle();

        final fade = find.ancestor(
          of: find.byType(MarkerOverlay),
          matching: find.byType(Opacity),
        );
        expect(fade, findsOneWidget);
        expect(
          find.descendant(
            of: fade,
            matching: find.byType(ComposeMarkerPreview),
          ),
          findsNothing,
        );
        expect(find.byType(ComposeMarkerPreview), findsOneWidget);
        await _drainComposeForm(tester);
      });

      testWidgets('typing the caption updates the preview card live', (
        tester,
      ) async {
        final container = _containerWithLocation(51.5, -0.1);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pump();
        await attachMapPatinaEngine(tester);
        await tester.tap(find.byKey(const Key('fab-create')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pin-create-post')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('compose-caption-box')));
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'hello preview');
        await tester.pump();

        expect(
          find.descendant(
            of: find.byType(ComposeMarkerPreview),
            matching: find.text('hello preview'),
          ),
          findsOneWidget,
        );
        await _drainComposeForm(tester);
      });

      testWidgets(
        "an edit-draft's image switches the preview to the photo form",
        (tester) async {
          final container = _containerWithLocation(
            51.5,
            -0.1,
            imageResolver: _fakeImage,
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await attachMapPatinaEngine(tester);

          final draft = buildPost(
            id: 'd1',
            image: const SignedMedia(key: 'k', token: 't'),
          );
          container
              .read(panelStackProvider.notifier)
              .push(CreatePostEntry(draft: draft));
          await tester.pumpAndSettle();

          final card = tester.widget<MarkerCard>(previewCardFinder());
          expect(card.form, const PhotoMarker());
          await _drainComposeForm(tester);
        },
      );

      group('headroom inset', () {
        testWidgets(
          'the applied top inset grows by kComposeMarkerHeadroomPx while '
          'composing',
          (tester) async {
            final container = _containerWithLocation(51.5, -0.1);
            final bindings = RecordingMapBindings();
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: const MaterialApp(home: MapScreen()),
              ),
            );
            await tester.pump();
            await attachMapPatinaEngine(tester, bindings: bindings);
            await tester.tap(find.byKey(const Key('fab-create')));
            await tester.pumpAndSettle();
            await tester.tap(find.byKey(const Key('pin-create-post')));
            await tester.pumpAndSettle();

            final lastInsets = bindings.calls.lastWhere(
              (c) => c.method == 'mapSetInsets',
            );
            expect(
              lastInsets.args['top'],
              closeTo(kComposeMarkerHeadroomPx, 0.01),
            );
            await _drainComposeForm(tester);
          },
        );

        testWidgets('adjust-pin drops the headroom back to zero', (
          tester,
        ) async {
          final container = _containerWithLocation(51.5, -0.1);
          final bindings = RecordingMapBindings();
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          await attachMapPatinaEngine(tester, bindings: bindings);
          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('pin-create-post')));
          await tester.pumpAndSettle();

          container.read(panelStackProvider.notifier).pop();
          await tester.pumpAndSettle();

          final lastInsets = bindings.calls.lastWhere(
            (c) => c.method == 'mapSetInsets',
          );
          expect(lastInsets.args['top'], 0.0);
          expect(lastInsets.args['bottom'], 0.0);
        });

        testWidgets(
          'attaching a photo mid-compose never re-applies the insets',
          (tester) async {
            final container = _containerWithLocation(51.5, -0.1);
            final bindings = RecordingMapBindings();
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: const MaterialApp(home: MapScreen()),
              ),
            );
            await tester.pump();
            await attachMapPatinaEngine(tester, bindings: bindings);
            await tester.tap(find.byKey(const Key('fab-create')));
            await tester.pumpAndSettle();
            await tester.tap(find.byKey(const Key('pin-create-post')));
            await tester.pumpAndSettle();

            final before = bindings.calls
                .where((c) => c.method == 'mapSetInsets')
                .length;

            container
                .read(createPostProvider.notifier)
                .setPhoto(XFile('img.jpg'));
            await tester.pumpAndSettle();

            final after = bindings.calls
                .where((c) => c.method == 'mapSetInsets')
                .length;
            expect(after, before);
            await _drainComposeForm(tester);
          },
        );
      });
    });
  });
}
