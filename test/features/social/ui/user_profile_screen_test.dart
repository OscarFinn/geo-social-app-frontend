import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/social/friend_request_view.dart';
import 'package:geo_social/features/profile/me_profile.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/features/social/relationship.dart';
import 'package:geo_social/features/social/user_card.dart';
import 'package:geo_social/features/social/user_profile.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/social/friend_graph_provider.dart';
import 'package:geo_social/features/profile/me_posts_provider.dart';
import 'package:geo_social/features/profile/me_profile_provider.dart';
import 'package:geo_social/features/social/user_profile_provider.dart';
import 'package:geo_social/features/social/ui/user_profile_screen.dart';

import '../../../support/fixtures.dart';

// ── Constants ─────────────────────────────────────────────────────────────────

const _kMyId = 'user_me';
const _kOtherId = 'user_other';

// ── Fixtures ──────────────────────────────────────────────────────────────────

MeProfile _meProfile({String? displayName}) => MeProfile(
  id: _kMyId,
  username: 'me_user',
  email: 'me@example.com',
  displayName: displayName,
  friendCount: 3,
  postCount: 2,
  createdAt: DateTime(2024, 1, 1),
);

UserProfile _otherProfile({Relationship relationship = Relationship.none}) =>
    UserProfile(
      id: _kOtherId,
      username: 'alice',
      displayName: 'Alice Smith',
      friendCount: 5,
      postCount: 10,
      createdAt: DateTime(2024, 1, 1),
      relationship: relationship,
    );

UserCard _card(String id, String username) =>
    UserCard(id: id, username: username);

FriendRequestView _request(String requestId, UserCard user) =>
    FriendRequestView(
      requestId: requestId,
      createdAt: DateTime(2026, 1, 1),
      user: user,
    );

// ── Fake APIs ─────────────────────────────────────────────────────────────────

class _FakeMeApi implements MeApi {
  _FakeMeApi(this._profile);
  final MeProfile _profile;

  @override
  Future<MeProfile> getMe() async => _profile;

  @override
  Future<MeProfile> updateMe({
    String? displayName,
    String? bio,
    String? avatarKey,
  }) async => _profile;
}

class _FakeMePostsApi implements MePostsApi {
  _FakeMePostsApi(this._posts);
  final List<Post> _posts;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getMyPosts() async =>
      (_posts, <String, PostStats>{});
}

class _FakeUsersApi implements UsersApi {
  _FakeUsersApi({required this.profile});
  final UserProfile profile;
  final List<Post> posts = const [];

  @override
  Future<List<UserCard>> searchUsers(String q) async => [];

  @override
  Future<UserProfile> getUser(String id) async => profile;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getUserPosts(
    String id, {
    required double lat,
    required double lng,
    int limit = 50,
    int offset = 0,
  }) async => (posts, <String, PostStats>{});
}

class _FakeFriendsApi implements FriendsApi {
  _FakeFriendsApi({
    List<UserCard>? friends,
    List<FriendRequestView>? incoming,
    List<FriendRequestView>? outgoing,
  }) : _friends = friends ?? [],
       _incoming = incoming ?? [],
       _outgoing = outgoing ?? [];

  final List<UserCard> _friends;
  final List<FriendRequestView> _incoming;
  final List<FriendRequestView> _outgoing;

  String? lastSentToId;
  String? lastAcceptedId;
  String? lastDeletedId;
  String? lastRemovedId;

  @override
  Future<List<UserCard>> getFriends() async => _friends;
  @override
  Future<List<FriendRequestView>> getIncoming() async => _incoming;
  @override
  Future<List<FriendRequestView>> getOutgoing() async => _outgoing;
  @override
  Future<Relationship> sendRequest(String addresseeId) async {
    lastSentToId = addresseeId;
    return Relationship.requestSent;
  }

  @override
  Future<void> acceptRequest(String requestId) async {
    lastAcceptedId = requestId;
  }

  @override
  Future<void> deleteRequest(String requestId) async {
    lastDeletedId = requestId;
  }

  @override
  Future<void> removeFriend(String userId) async {
    lastRemovedId = userId;
  }
}

// ── Pump helpers ──────────────────────────────────────────────────────────────

class _AuthNotifier extends AuthNotifier {
  @override
  AuthAndSession build() => (
    account: const AuthState(accessToken: 'fake', userId: _kMyId),
    sessionExpired: false,
  );
}

Future<ProviderContainer> _pumpSelf(
  WidgetTester tester, {
  MeProfile? meProfile,
  List<Post> ownPosts = const [],
}) async {
  final container = ProviderContainer(
    overrides: [
      authProvider.overrideWith(_AuthNotifier.new),
      meApiProvider.overrideWithValue(_FakeMeApi(meProfile ?? _meProfile())),
      mePostsApiProvider.overrideWithValue(_FakeMePostsApi(ownPosts)),
      friendsApiProvider.overrideWithValue(_FakeFriendsApi()),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        home: Scaffold(body: UserProfileScreen(userId: _kMyId)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<ProviderContainer> _pumpOther(
  WidgetTester tester, {
  UserProfile? profile,
  _FakeFriendsApi? friendsApi,
}) async {
  final container = ProviderContainer(
    overrides: [
      authProvider.overrideWith(_AuthNotifier.new),
      meApiProvider.overrideWithValue(_FakeMeApi(_meProfile())),
      usersApiProvider.overrideWithValue(
        _FakeUsersApi(profile: profile ?? _otherProfile()),
      ),
      friendsApiProvider.overrideWithValue(friendsApi ?? _FakeFriendsApi()),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        home: Scaffold(body: UserProfileScreen(userId: _kOtherId)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  group('ProfileScreen — self', () {
    testWidgets('shows display name when set', (tester) async {
      await _pumpSelf(tester, meProfile: _meProfile(displayName: 'Oscar'));
      expect(find.text('Oscar'), findsWidgets);
    });

    testWidgets('falls back to username when no display name', (tester) async {
      await _pumpSelf(tester, meProfile: _meProfile(displayName: null));
      expect(find.text('me_user'), findsWidgets);
    });

    testWidgets('shows Friends nav item', (tester) async {
      await _pumpSelf(tester);
      expect(find.byTooltip('Friends'), findsOneWidget);
    });

    testWidgets('shows Drafts nav item', (tester) async {
      await _pumpSelf(tester);
      expect(find.byTooltip('Drafts'), findsOneWidget);
    });

    testWidgets('shows Edit Profile nav item', (tester) async {
      await _pumpSelf(tester);
      expect(find.byTooltip('Edit Profile'), findsOneWidget);
    });

    testWidgets('shows Recently Deleted nav item', (tester) async {
      await _pumpSelf(tester);
      expect(find.byTooltip('Recently Deleted'), findsOneWidget);
    });

    testWidgets('tapping Friends pushes FriendsEntry', (tester) async {
      final c = await _pumpSelf(tester);
      await tester.tap(find.byTooltip('Friends'));
      await tester.pumpAndSettle();
      expect(c.read(panelStackProvider).last, equals(const FriendsEntry()));
    });

    testWidgets('tapping Drafts pushes DraftsEntry', (tester) async {
      final c = await _pumpSelf(tester);
      await tester.tap(find.byTooltip('Drafts'));
      await tester.pumpAndSettle();
      expect(c.read(panelStackProvider).last, equals(const DraftsEntry()));
    });

    testWidgets('tapping Edit Profile pushes EditProfileEntry', (tester) async {
      final c = await _pumpSelf(tester);
      await tester.tap(find.byTooltip('Edit Profile'));
      await tester.pumpAndSettle();
      expect(c.read(panelStackProvider).last, equals(const EditProfileEntry()));
    });

    testWidgets('tapping Recently Deleted pushes RecentlyDeletedEntry', (
      tester,
    ) async {
      final c = await _pumpSelf(tester);
      await tester.tap(find.byTooltip('Recently Deleted'));
      await tester.pumpAndSettle();
      expect(
        c.read(panelStackProvider).last,
        equals(const RecentlyDeletedEntry()),
      );
    });

    testWidgets('shows own posts in list', (tester) async {
      final post = buildPost(id: 'p1', userId: _kMyId, body: 'my post body');
      await _pumpSelf(tester, ownPosts: [post]);
      expect(find.text('my post body'), findsOneWidget);
    });

    testWidgets('shows empty state when no own posts', (tester) async {
      await _pumpSelf(tester);
      expect(find.text('No posts yet'), findsOneWidget);
    });
  });

  group('ProfileScreen — other user', () {
    testWidgets('shows other user display name', (tester) async {
      await _pumpOther(tester);
      expect(find.text('Alice Smith'), findsWidgets);
    });

    testWidgets('shows Add friend when relationship is none', (tester) async {
      await _pumpOther(tester);
      expect(find.byTooltip('Add friend'), findsOneWidget);
    });

    testWidgets('tapping Add friend calls sendRequest', (tester) async {
      final api = _FakeFriendsApi();
      await _pumpOther(tester, friendsApi: api);
      await tester.tap(find.byTooltip('Add friend'));
      await tester.pumpAndSettle();
      expect(api.lastSentToId, _kOtherId);
    });

    testWidgets('shows Cancel request when requestSent', (tester) async {
      final other = _card(_kOtherId, 'alice');
      final api = _FakeFriendsApi(outgoing: [_request('req1', other)]);
      await _pumpOther(tester, friendsApi: api);
      expect(find.byTooltip('Cancel request'), findsOneWidget);
    });

    testWidgets('tapping Cancel request calls deleteRequest', (tester) async {
      final other = _card(_kOtherId, 'alice');
      final api = _FakeFriendsApi(outgoing: [_request('req1', other)]);
      await _pumpOther(tester, friendsApi: api);
      await tester.tap(find.byTooltip('Cancel request'));
      await tester.pumpAndSettle();
      expect(api.lastDeletedId, 'req1');
    });

    testWidgets('shows Accept and Decline when requestReceived', (
      tester,
    ) async {
      final other = _card(_kOtherId, 'alice');
      final api = _FakeFriendsApi(incoming: [_request('req2', other)]);
      await _pumpOther(tester, friendsApi: api);
      expect(find.byTooltip('Accept'), findsOneWidget);
      expect(find.byTooltip('Decline'), findsOneWidget);
    });

    testWidgets('tapping Accept calls acceptRequest', (tester) async {
      final other = _card(_kOtherId, 'alice');
      final api = _FakeFriendsApi(incoming: [_request('req2', other)]);
      await _pumpOther(tester, friendsApi: api);
      await tester.tap(find.byTooltip('Accept'));
      await tester.pumpAndSettle();
      expect(api.lastAcceptedId, 'req2');
    });

    testWidgets('tapping Decline calls deleteRequest', (tester) async {
      final other = _card(_kOtherId, 'alice');
      final api = _FakeFriendsApi(incoming: [_request('req2', other)]);
      await _pumpOther(tester, friendsApi: api);
      await tester.tap(find.byTooltip('Decline'));
      await tester.pumpAndSettle();
      expect(api.lastDeletedId, 'req2');
    });

    testWidgets('shows Remove friend when friends', (tester) async {
      final other = _card(_kOtherId, 'alice');
      final api = _FakeFriendsApi(friends: [other]);
      await _pumpOther(tester, friendsApi: api);
      expect(find.byTooltip('Remove friend'), findsOneWidget);
    });

    testWidgets('tapping Remove friend calls removeFriend', (tester) async {
      final other = _card(_kOtherId, 'alice');
      final api = _FakeFriendsApi(friends: [other]);
      await _pumpOther(tester, friendsApi: api);
      await tester.tap(find.byTooltip('Remove friend'));
      await tester.pumpAndSettle();
      expect(api.lastRemovedId, _kOtherId);
    });

    testWidgets('shows 500m empty state when no nearby posts', (tester) async {
      await _pumpOther(tester);
      expect(find.text('Get within 500 m to see their posts'), findsOneWidget);
    });
  });
}
