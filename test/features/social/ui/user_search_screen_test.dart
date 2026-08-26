import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/social/friend_request_view.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/features/social/relationship.dart';
import 'package:geo_social/features/social/user_card.dart';
import 'package:geo_social/features/social/user_profile.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/social/friend_graph_provider.dart';
import 'package:geo_social/features/social/user_profile_provider.dart';
import 'package:geo_social/features/social/ui/user_search_screen.dart';

// ── Fixtures ──────────────────────────────────────────────────────────────────

UserCard _card(String id, {String? username}) =>
    UserCard(id: id, username: username ?? 'user_$id');

FriendRequestView _request(String reqId, UserCard user) => FriendRequestView(
  requestId: reqId,
  createdAt: DateTime(2026, 1, 1),
  user: user,
);

// ── Fakes ─────────────────────────────────────────────────────────────────────

class _FakeUsersApi implements UsersApi {
  _FakeUsersApi({List<UserCard>? results}) : _results = results ?? [];

  final List<UserCard> _results;

  @override
  Future<List<UserCard>> searchUsers(String q) async => _results;

  @override
  Future<UserProfile> getUser(String id) async => throw UnimplementedError();

  @override
  Future<(List<Post>, Map<String, PostStats>)> getUserPosts(
    String id, {
    required double lat,
    required double lng,
    int limit = 50,
    int offset = 0,
  }) async => throw UnimplementedError();
}

class _FakeFriendsApi implements FriendsApi {
  _FakeFriendsApi({List<UserCard>? friends, List<FriendRequestView>? outgoing})
    : _friends = friends ?? [],
      _outgoing = outgoing ?? [];

  final List<UserCard> _friends;
  final List<FriendRequestView> _outgoing;

  String? lastSentTo;
  String? lastAcceptedId;

  @override
  Future<List<UserCard>> getFriends() async => _friends;
  @override
  Future<List<FriendRequestView>> getIncoming() async => [];
  @override
  Future<List<FriendRequestView>> getOutgoing() async => _outgoing;
  @override
  Future<Relationship> sendRequest(String addresseeId) async {
    lastSentTo = addresseeId;
    return Relationship.requestSent;
  }

  @override
  Future<void> acceptRequest(String requestId) async {
    lastAcceptedId = requestId;
  }

  @override
  Future<void> deleteRequest(String requestId) async {}
  @override
  Future<void> removeFriend(String userId) async {}
}

// ── Auth double ───────────────────────────────────────────────────────────────

class _AuthNotifier extends AuthNotifier {
  @override
  AuthAndSession build() => (
    account: const AuthState(accessToken: 'fake', userId: 'me'),
    sessionExpired: false,
  );
}

// ── Pump helper ───────────────────────────────────────────────────────────────

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required _FakeUsersApi usersApi,
  _FakeFriendsApi? friendsApi,
}) async {
  final container = ProviderContainer(
    overrides: [
      authProvider.overrideWith(_AuthNotifier.new),
      usersApiProvider.overrideWithValue(usersApi),
      friendsApiProvider.overrideWithValue(friendsApi ?? _FakeFriendsApi()),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: UserSearchScreen())),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  group('UserSearchScreen', () {
    testWidgets('shows prompt text before any query is entered', (
      tester,
    ) async {
      await _pump(tester, usersApi: _FakeUsersApi());
      expect(find.text('Search for people by username'), findsOneWidget);
    });

    testWidgets('shows results after typing a query', (tester) async {
      final alice = _card('a', username: 'alice');
      await _pump(tester, usersApi: _FakeUsersApi(results: [alice]));

      await tester.enterText(find.byType(TextField), 'ali');
      await tester.pumpAndSettle();

      expect(find.text('alice'), findsOneWidget);
    });

    testWidgets('shows Add button for unconnected user', (tester) async {
      final alice = _card('a', username: 'alice');
      await _pump(
        tester,
        usersApi: _FakeUsersApi(results: [alice]),
        friendsApi: _FakeFriendsApi(),
      );

      await tester.enterText(find.byType(TextField), 'ali');
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.person_add), findsOneWidget);
    });

    testWidgets('tapping Add calls sendRequest with the correct user id', (
      tester,
    ) async {
      final alice = _card('a', username: 'alice');
      final friendsApi = _FakeFriendsApi();
      await _pump(
        tester,
        usersApi: _FakeUsersApi(results: [alice]),
        friendsApi: friendsApi,
      );

      await tester.enterText(find.byType(TextField), 'ali');
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.person_add));
      await tester.pumpAndSettle();

      expect(friendsApi.lastSentTo, equals('a'));
    });

    testWidgets('shows Pending icon when request already sent', (tester) async {
      final alice = _card('a', username: 'alice');
      await _pump(
        tester,
        usersApi: _FakeUsersApi(results: [alice]),
        friendsApi: _FakeFriendsApi(outgoing: [_request('r1', alice)]),
      );

      await tester.enterText(find.byType(TextField), 'ali');
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.schedule), findsOneWidget);
      expect(find.byIcon(Icons.person_add), findsNothing);
    });

    testWidgets('shows Friends icon when already friends', (tester) async {
      final alice = _card('a', username: 'alice');
      await _pump(
        tester,
        usersApi: _FakeUsersApi(results: [alice]),
        friendsApi: _FakeFriendsApi(friends: [alice]),
      );

      await tester.enterText(find.byType(TextField), 'ali');
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.people), findsOneWidget);
    });

    testWidgets('shows accept icon when request received', (tester) async {
      final alice = _card('a', username: 'alice');
      // Seed the graph with alice as an incoming request via a fake that
      // overrides getIncoming.
      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith(_AuthNotifier.new),
          usersApiProvider.overrideWithValue(_FakeUsersApi(results: [alice])),
          friendsApiProvider.overrideWithValue(_IncomingFakeFriendsApi(alice)),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: UserSearchScreen())),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'ali');
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.person_add_alt_1), findsOneWidget);
    });

    testWidgets('back button pops the panel stack', (tester) async {
      final c = await _pump(tester, usersApi: _FakeUsersApi());
      // UserSearchEntry is only ever reached from FriendsEntry already on the
      // stack, so depth is 2 — the back arrow appears at that depth and pops
      // one level, back to Friends.
      c.read(panelStackProvider.notifier)
        ..push(const FriendsEntry())
        ..push(const UserSearchEntry());
      await tester.pump();

      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();

      expect(c.read(panelStackProvider), const [FriendsEntry()]);
    });
  });
}

class _IncomingFakeFriendsApi implements FriendsApi {
  _IncomingFakeFriendsApi(this._user);
  final UserCard _user;

  String? lastAcceptedId;

  @override
  Future<List<UserCard>> getFriends() async => [];
  @override
  Future<List<FriendRequestView>> getIncoming() async => [
    FriendRequestView(requestId: 'r1', createdAt: DateTime(2026), user: _user),
  ];
  @override
  Future<List<FriendRequestView>> getOutgoing() async => [];
  @override
  Future<Relationship> sendRequest(String addresseeId) async =>
      Relationship.requestSent;
  @override
  Future<void> acceptRequest(String requestId) async {
    lastAcceptedId = requestId;
  }

  @override
  Future<void> deleteRequest(String requestId) async {}
  @override
  Future<void> removeFriend(String userId) async {}
}
