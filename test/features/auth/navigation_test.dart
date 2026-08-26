import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/app/main.dart';
import 'package:geo_social/features/social/friend_request_view.dart';
import 'package:geo_social/features/profile/me_profile.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/features/social/relationship.dart';
import 'package:geo_social/features/social/user_card.dart';
import 'package:geo_social/features/social/user_profile.dart';
import 'package:geo_social/features/social/friend_graph_provider.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/profile/me_posts_provider.dart';
import 'package:geo_social/features/profile/me_profile_provider.dart';
import 'package:geo_social/features/social/user_profile_provider.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/features/social/ui/user_profile_screen.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../support/pump_map_patina.dart';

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

// ── Auth doubles ──────────────────────────────────────────────────────────────

/// Immediately guest (null) — no storage restore, no HTTP.
class _GuestNotifier extends AuthNotifier {
  @override
  AuthAndSession build() => (account: null, sessionExpired: false);
}

/// Immediately authenticated — no storage restore, no HTTP.
class _AuthenticatedNotifier extends AuthNotifier {
  @override
  AuthAndSession build() => (
    account: const AuthState(accessToken: 'test-token', userId: 'test_user'),
    sessionExpired: false,
  );
}

// ── API stubs ─────────────────────────────────────────────────────────────────

class _StubMeApi implements MeApi {
  @override
  Future<MeProfile> getMe() async => MeProfile(
    id: 'test_user',
    username: 'test',
    email: 'test@test.com',
    displayName: null,
    friendCount: 0,
    postCount: 0,
    createdAt: DateTime(2024),
  );

  @override
  Future<MeProfile> updateMe({
    String? displayName,
    String? bio,
    String? avatarKey,
  }) async => getMe();
}

class _StubMePostsApi implements MePostsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getMyPosts() async =>
      (<Post>[], <String, PostStats>{});
}

class _StubFriendsApi implements FriendsApi {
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

class _StubUsersApi implements UsersApi {
  @override
  Future<List<UserCard>> searchUsers(String q) async => [];
  @override
  Future<UserProfile> getUser(String id) async => UserProfile(
    id: id,
    username: 'stub',
    displayName: null,
    friendCount: 0,
    postCount: 0,
    createdAt: DateTime(2024),
    relationship: Relationship.none,
  );
  @override
  Future<(List<Post>, Map<String, PostStats>)> getUserPosts(
    String id, {
    required double lat,
    required double lng,
    int limit = 50,
    int offset = 0,
  }) async => (<Post>[], <String, PostStats>{});
}

class _FakePathProviderPlatform extends PathProviderPlatform {
  @override
  Future<String?> getApplicationCachePath() async => Directory.systemTemp.path;
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
    // MapScreen gates its MapPatina mount on a resolved cache dir, and pin
    // placement needs that engine's pose — without this the map never mounts.
    PathProviderPlatform.instance = _FakePathProviderPlatform();
  });

  group('Navigation', () {
    group('given a guest (unauthenticated) user', () {
      testWidgets('when the app launches, then the map screen is shown', (
        tester,
      ) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [authProvider.overrideWith(_GuestNotifier.new)],
            child: const GeoSocialApp(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('map-screen')), findsOneWidget);
      });
    });

    group('given an authenticated user', () {
      testWidgets('when the app launches, then the map screen is shown', (
        tester,
      ) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [authProvider.overrideWith(_AuthenticatedNotifier.new)],
            child: const GeoSocialApp(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('map-screen')), findsOneWidget);
      });

      testWidgets(
        'when the create FAB is tapped, the placed-pin options bar is shown',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                authProvider.overrideWith(_AuthenticatedNotifier.new),
                locationProvider.overrideWith(
                  (ref) => Stream.value(_pos(51.5, -0.1)),
                ),
              ],
              child: const GeoSocialApp(),
            ),
          );
          await tester.pumpAndSettle();
          // Placement refuses without a live pose to snapshot, and its
          // overlays only mount once the camera settles on the framing.
          await attachMapPatinaEngine(tester);
          await tester.pump(); // one render tick, so a pose exists to snapshot
          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('pin-cancel')), findsOneWidget);
        },
      );

      testWidgets(
        'when the profile FAB is tapped, then the profile panel is shown',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                authProvider.overrideWith(_AuthenticatedNotifier.new),
                meApiProvider.overrideWithValue(_StubMeApi()),
                mePostsApiProvider.overrideWithValue(_StubMePostsApi()),
                friendsApiProvider.overrideWithValue(_StubFriendsApi()),
                usersApiProvider.overrideWithValue(_StubUsersApi()),
              ],
              child: const GeoSocialApp(),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('fab-profile')));
          await tester.pumpAndSettle();
          expect(find.byType(UserProfileScreen), findsOneWidget);
        },
      );
    });
  });
}
