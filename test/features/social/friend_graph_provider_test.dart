import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/social/friend_request_view.dart';
import 'package:geo_social/features/social/relationship.dart';
import 'package:geo_social/features/social/user_card.dart';
import 'package:geo_social/features/social/friend_graph_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/profile/me_profile.dart';
import 'package:geo_social/features/profile/me_profile_provider.dart';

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
    Relationship sendResult = Relationship.requestSent,
  }) : _friends = friends ?? [],
       _incoming = incoming ?? [],
       _outgoing = outgoing ?? [],
       _sendResult = sendResult;

  List<UserCard> _friends;
  List<FriendRequestView> _incoming;
  List<FriendRequestView> _outgoing;
  final Relationship _sendResult;

  @override
  Future<List<UserCard>> getFriends() async => _friends;

  @override
  Future<List<FriendRequestView>> getIncoming() async => _incoming;

  @override
  Future<List<FriendRequestView>> getOutgoing() async => _outgoing;

  @override
  Future<Relationship> sendRequest(String addresseeId) async {
    if (_sendResult == Relationship.requestSent) {
      // Simulate the server adding the new request to the outgoing list.
      _outgoing = [
        ..._outgoing,
        _request('req_$addresseeId', _card(addresseeId)),
      ];
    }
    return _sendResult;
  }

  @override
  Future<void> acceptRequest(String requestId) async {}

  @override
  Future<void> deleteRequest(String requestId) async {}

  @override
  Future<void> removeFriend(String userId) async {}
}

class _FailingFriendsApi extends _FakeFriendsApi {
  _FailingFriendsApi() : super();

  bool failNext = false;

  @override
  Future<void> acceptRequest(String requestId) async {
    if (failNext) throw Exception('network error');
  }
}

ProviderContainer _container(_FakeFriendsApi api) =>
    ProviderContainer(overrides: [friendsApiProvider.overrideWithValue(api)]);

// ── Fan-out stand-ins ─────────────────────────────────────────────────────────
//
// Both count builds, so a test can assert which downstream providers a
// friendship change invalidates without standing up the real map fetch stack
// or a network-backed profile.

class _CountingMapNotifier extends MapNotifier {
  int builds = 0;

  @override
  MapState build() {
    builds++;
    return MapState.initial();
  }
}

class _CountingMeProfileNotifier extends MeProfileNotifier {
  int builds = 0;

  @override
  Future<MeProfile> build() async {
    builds++;
    return MeProfile(
      id: 'me',
      username: 'me',
      email: 'me@example.com',
      friendCount: 0,
      postCount: 0,
      createdAt: DateTime(2026, 1, 1),
    );
  }
}

({
  ProviderContainer container,
  _CountingMapNotifier map,
  _CountingMeProfileNotifier profile,
})
_fanOutContainer(_FakeFriendsApi api) {
  final map = _CountingMapNotifier();
  final profile = _CountingMeProfileNotifier();
  final container = ProviderContainer(
    overrides: [
      friendsApiProvider.overrideWithValue(api),
      mapDataProvider.overrideWith(() => map),
      meProfileProvider.overrideWith(() => profile),
    ],
  );
  // Both have to stay subscribed for an invalidate to rebuild them at all.
  container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
  container.listen(meProfileProvider, (_, _) {}, fireImmediately: true);
  return (container: container, map: map, profile: profile);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('friendGraphProvider', () {
    test('build loads friends, incoming, and outgoing in parallel', () async {
      final alice = _card('a');
      final bob = _card('b');
      final req = _request('r1', bob);

      final container = _container(
        _FakeFriendsApi(friends: [alice], incoming: [req], outgoing: []),
      );
      addTearDown(container.dispose);

      final graph = await container.read(friendGraphProvider.future);

      expect(graph.friends.map((u) => u.id), ['a']);
      expect(graph.incoming.map((r) => r.requestId), ['r1']);
      expect(graph.outgoing, isEmpty);
    });

    group('sendRequest', () {
      test('returns request_sent → user appears in outgoing', () async {
        final alice = _card('a');
        final container = _container(
          _FakeFriendsApi(sendResult: Relationship.requestSent),
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        await container.read(friendGraphProvider.notifier).sendRequest(alice);

        final graph = container.read(friendGraphProvider).value!;
        expect(graph.outgoing.any((r) => r.user.id == 'a'), isTrue);
      });

      test(
        'returns friends (auto-accept) → user appears in friends, not outgoing',
        () async {
          final alice = _card('a');
          final container = _container(
            _FakeFriendsApi(sendResult: Relationship.friends),
          );
          addTearDown(container.dispose);

          await container.read(friendGraphProvider.future);
          await container.read(friendGraphProvider.notifier).sendRequest(alice);

          final graph = container.read(friendGraphProvider).value!;
          expect(graph.friends.any((u) => u.id == 'a'), isTrue);
          expect(graph.outgoing, isEmpty);
        },
      );
    });

    group('acceptRequest', () {
      test('moves user from incoming to friends', () async {
        final bob = _card('b');
        final req = _request('r1', bob);
        final container = _container(_FakeFriendsApi(incoming: [req]));
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        await container.read(friendGraphProvider.notifier).acceptRequest(req);

        final graph = container.read(friendGraphProvider).value!;
        expect(graph.friends.any((u) => u.id == 'b'), isTrue);
        expect(graph.incoming, isEmpty);
      });
    });

    group('declineRequest', () {
      test('removes request from incoming', () async {
        final bob = _card('b');
        final req = _request('r1', bob);
        final container = _container(_FakeFriendsApi(incoming: [req]));
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        await container.read(friendGraphProvider.notifier).declineRequest('r1');

        final graph = container.read(friendGraphProvider).value!;
        expect(graph.incoming, isEmpty);
      });
    });

    group('cancelRequest', () {
      test('removes request from outgoing', () async {
        final alice = _card('a');
        final req = _request('r1', alice);
        final container = _container(_FakeFriendsApi(outgoing: [req]));
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        await container.read(friendGraphProvider.notifier).cancelRequest('r1');

        final graph = container.read(friendGraphProvider).value!;
        expect(graph.outgoing, isEmpty);
      });
    });

    group('removeFriend', () {
      test('removes user from friends', () async {
        final alice = _card('a');
        final container = _container(_FakeFriendsApi(friends: [alice]));
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        await container.read(friendGraphProvider.notifier).removeFriend('a');

        final graph = container.read(friendGraphProvider).value!;
        expect(graph.friends, isEmpty);
      });
    });

    // A friendship change alters what the server will send, but the client has
    // no scoped way to ask for it — only a teardown of the whole map state,
    // which costs the loaded disc. Both paths leave map data alone until an
    // endpoint exists to fetch a friend's already-published posts.
    group('fan-out', () {
      test('accepting a request leaves map data alone', () async {
        final bob = _card('b');
        final req = _request('r1', bob);
        final (:container, :map, :profile) = _fanOutContainer(
          _FakeFriendsApi(incoming: [req]),
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        final buildsBefore = map.builds;
        await container.read(friendGraphProvider.notifier).acceptRequest(req);
        await pumpEventQueue();

        expect(map.builds, buildsBefore);
      });

      test('removing a friend leaves map data alone', () async {
        final alice = _card('a');
        final (:container, :map, :profile) = _fanOutContainer(
          _FakeFriendsApi(friends: [alice]),
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        final buildsBefore = map.builds;
        await container.read(friendGraphProvider.notifier).removeFriend('a');
        await pumpEventQueue();

        expect(map.builds, buildsBefore);
      });

      test('both paths still refresh the profile', () async {
        final bob = _card('b');
        final req = _request('r1', bob);
        final (:container, :map, :profile) = _fanOutContainer(
          _FakeFriendsApi(incoming: [req], friends: [_card('a')]),
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        final buildsBefore = profile.builds;

        await container.read(friendGraphProvider.notifier).acceptRequest(req);
        await pumpEventQueue();
        expect(profile.builds, buildsBefore + 1);

        await container.read(friendGraphProvider.notifier).removeFriend('a');
        await pumpEventQueue();
        expect(profile.builds, buildsBefore + 2);
      });
    });

    group('on api failure', () {
      test('refetches the graph to land on server truth', () async {
        final bob = _card('b');
        final req = _request('r1', bob);
        final api = _FailingFriendsApi()
          .._friends = []
          .._incoming = [req]
          .._outgoing = [];
        final container = ProviderContainer(
          overrides: [friendsApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);

        api.failNext = true;
        // acceptRequest will throw; notifier should invalidate and re-build
        await expectLater(
          container.read(friendGraphProvider.notifier).acceptRequest(req),
          throwsA(isA<Exception>()),
        );

        // After the throw the provider rebuilds — wait for the new future.
        final graph = await container.read(friendGraphProvider.future);
        // Graph matches the fake server state: bob still in incoming.
        expect(graph.incoming.any((r) => r.requestId == 'r1'), isTrue);
      });
    });
  });
}
