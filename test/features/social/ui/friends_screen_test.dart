import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/social/friend_request_view.dart';
import 'package:geo_social/features/social/relationship.dart';
import 'package:geo_social/features/social/user_card.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/social/friend_graph_provider.dart';
import 'package:geo_social/features/social/ui/friends_screen.dart';

// ── Fixtures ──────────────────────────────────────────────────────────────────

UserCard _card(String id, {String? username}) =>
    UserCard(id: id, username: username ?? 'user_$id');

FriendRequestView _request(String reqId, UserCard user) => FriendRequestView(
  requestId: reqId,
  createdAt: DateTime(2026, 1, 1),
  user: user,
);

// ── Fake API ──────────────────────────────────────────────────────────────────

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

  String? lastAcceptedId;
  String? lastDeclinedId;
  int getFriendsCallCount = 0;

  @override
  Future<List<UserCard>> getFriends() async {
    getFriendsCallCount++;
    return _friends;
  }

  @override
  Future<List<FriendRequestView>> getIncoming() async => _incoming;
  @override
  Future<List<FriendRequestView>> getOutgoing() async => _outgoing;
  @override
  Future<Relationship> sendRequest(String addresseeId) async =>
      Relationship.requestSent;
  @override
  Future<void> acceptRequest(String requestId) async {
    lastAcceptedId = requestId;
  }

  @override
  Future<void> deleteRequest(String requestId) async {
    lastDeclinedId = requestId;
  }

  @override
  Future<void> removeFriend(String userId) async {}
}

// ── Pump helper ───────────────────────────────────────────────────────────────

Future<ProviderContainer> _pump(
  WidgetTester tester,
  _FakeFriendsApi api,
) async {
  final container = ProviderContainer(
    overrides: [friendsApiProvider.overrideWithValue(api)],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: FriendsScreen())),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('FriendsScreen', () {
    testWidgets('shows empty state when no friends', (tester) async {
      await _pump(tester, _FakeFriendsApi());
      expect(find.text('No friends yet'), findsOneWidget);
    });

    testWidgets('renders each friend by username', (tester) async {
      final alice = _card('a', username: 'alice');
      await _pump(tester, _FakeFriendsApi(friends: [alice]));
      expect(find.text('alice'), findsOneWidget);
    });

    testWidgets('tapping a friend pushes UserProfileEntry', (tester) async {
      final alice = _card('a', username: 'alice');
      final c = await _pump(tester, _FakeFriendsApi(friends: [alice]));

      await tester.tap(find.text('alice'));
      await tester.pumpAndSettle();

      expect(
        c.read(panelStackProvider).last,
        equals(const UserProfileEntry('a')),
      );
    });

    testWidgets('calls refresh() on open, re-fetching the graph', (
      tester,
    ) async {
      final alice = _card('a', username: 'alice');
      final api = _FakeFriendsApi(friends: [alice]);
      await _pump(tester, api);

      // build() and the post-frame refresh() each fetch friends once.
      expect(api.getFriendsCallCount, 2);
    });

    testWidgets('tapping search icon pushes UserSearchEntry', (tester) async {
      final c = await _pump(tester, _FakeFriendsApi());

      await tester.tap(find.byIcon(Icons.person_search));
      await tester.pumpAndSettle();

      expect(c.read(panelStackProvider).last, equals(const UserSearchEntry()));
    });

    group('incoming requests section', () {
      testWidgets('no requests section when incoming is empty', (tester) async {
        await _pump(tester, _FakeFriendsApi());
        expect(find.text('Received'), findsNothing);
      });

      testWidgets('shows all incoming requests with accept and decline', (
        tester,
      ) async {
        final bob = _card('b', username: 'bob');
        final carol = _card('c', username: 'carol');
        await _pump(
          tester,
          _FakeFriendsApi(
            incoming: [_request('r1', bob), _request('r2', carol)],
          ),
        );

        expect(find.text('bob'), findsOneWidget);
        expect(find.text('carol'), findsOneWidget);
        expect(find.text('Accept'), findsNWidgets(2));
        expect(find.text('Decline'), findsNWidgets(2));
      });

      testWidgets('accept calls notifier.acceptRequest with correct id', (
        tester,
      ) async {
        final api = _FakeFriendsApi(incoming: [_request('r1', _card('b'))]);
        await _pump(tester, api);

        await tester.tap(find.text('Accept').first);
        await tester.pumpAndSettle();

        expect(api.lastAcceptedId, equals('r1'));
      });

      testWidgets('decline calls notifier.declineRequest with correct id', (
        tester,
      ) async {
        final api = _FakeFriendsApi(incoming: [_request('r1', _card('b'))]);
        await _pump(tester, api);

        await tester.tap(find.text('Decline').first);
        await tester.pumpAndSettle();

        expect(api.lastDeclinedId, equals('r1'));
      });

      testWidgets('shows outgoing requests with cancel', (tester) async {
        final dave = _card('d', username: 'dave');
        await _pump(tester, _FakeFriendsApi(outgoing: [_request('r3', dave)]));

        expect(find.text('dave'), findsOneWidget);
        expect(find.text('Cancel'), findsOneWidget);
      });
    });
  });
}
