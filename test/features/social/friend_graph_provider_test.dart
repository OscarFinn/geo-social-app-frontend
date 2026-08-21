import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/features/social/friend_graph.dart';
import 'package:geo_social/features/social/friend_request_view.dart';
import 'package:geo_social/features/social/relationship.dart';
import 'package:geo_social/features/social/user_card.dart';
import 'package:geo_social/features/social/friend_graph_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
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

/// Fails `getFriends` on demand, standing in for a `refresh()` whose
/// re-fetch hits a network error.
class _FailingRefreshFriendsApi extends _FakeFriendsApi {
  _FailingRefreshFriendsApi() : super();

  bool failNext = false;

  @override
  Future<List<UserCard>> getFriends() async {
    if (failNext) throw Exception('network error');
    return super.getFriends();
  }
}

// mapDataProvider is stubbed even here: acceptRequest/removeFriend both read
// it for the resync trigger, and the real notifier's build() subscribes to
// locationProvider, which needs a platform channel flutter_test doesn't
// provide. The stub starts at MapState.initial() — both positions null — so
// the resync is skipped without a test having to care.
ProviderContainer _container(_FakeFriendsApi api) => ProviderContainer(
  overrides: [
    friendsApiProvider.overrideWithValue(api),
    mapDataProvider.overrideWith(_StubMapNotifier.new),
  ],
);

// ── Map resync stand-ins ─────────────────────────────────────────────────────
//
// Isolates the resync trigger from the real sweep/GPS machinery: a stub
// notifier whose position a test sets directly, and a fake API that records
// every `/map/friend` call and lets the test resolve or fail it explicitly.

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

MapDeltaResult _deltaResult({
  required int baseTime,
  NearPointColumns? near,
  List<String>? removedPoints,
}) => MapDeltaResult(
  header: MapWireHeader(
    version: 5,
    baseLat: 51.5,
    baseLng: -0.1,
    baseTime: baseTime,
    latScale: 1,
    lngScale: 1,
  ),
  near: near ?? NearPointColumns.empty,
  removedPoints: removedPoints,
  far: null,
  removedCells: null,
  payloadBytes: 100,
  serverTimeMs: 10,
);

class _FriendResyncCall {
  const _FriendResyncCall({
    required this.userId,
    required this.lat,
    required this.lng,
  });
  final String userId;
  final double lat;
  final double lng;
}

class _FakeResyncMapApi implements MapApi {
  final List<_FriendResyncCall> calls = [];
  final List<Completer<MapDeltaResult>> _completers = [];

  void completeNext(MapDeltaResult result) =>
      _completers.removeAt(0).complete(result);
  void failNext(Object error) => _completers.removeAt(0).completeError(error);

  @override
  Future<MapDeltaResult> getFriendResync({
    required String userId,
    required double lat,
    required double lng,
  }) {
    calls.add(_FriendResyncCall(userId: userId, lat: lat, lng: lng));
    final c = Completer<MapDeltaResult>();
    _completers.add(c);
    return c.future;
  }

  // Unused by this file's tests — the map notifier is stubbed, never fetches.
  @override
  Future<MapResult> getMap({
    required double lat,
    required double lng,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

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
  }) => throw UnimplementedError();

  @override
  Future<MapStatsResult> getMapStats({
    required double lat,
    required double lng,
    required DateTime since,
  }) => throw UnimplementedError();
}

/// A position a test can set directly, standing in for whatever a real
/// sweep would have committed — the resync trigger only reads
/// `lastFetchPosition`/`sweepPosition`, never drives a sweep itself.
class _StubMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();

  void setPosition({Position? lastFetch, Position? sweep}) {
    state = state.copyWith(lastFetchPosition: lastFetch, sweepPosition: sweep);
  }
}

({
  ProviderContainer container,
  _FakeResyncMapApi mapApi,
  _StubMapNotifier map,
})
_resyncContainer(_FakeFriendsApi friendsApi) {
  final map = _StubMapNotifier();
  final mapApi = _FakeResyncMapApi();
  final container = ProviderContainer(
    overrides: [
      friendsApiProvider.overrideWithValue(friendsApi),
      mapApiProvider.overrideWithValue(mapApi),
      mapDataProvider.overrideWith(() => map),
    ],
  );
  container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
  return (container: container, mapApi: mapApi, map: map);
}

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

    // A friendship change patches mapDataProvider directly (applyFriendResync)
    // rather than invalidating it — see the 'map resync trigger' group below
    // for that. Both paths here run with no position set, so the resync is
    // skipped, and either way a patch is not a rebuild: `map.builds` must
    // stay flat.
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

    group('map resync trigger', () {
      test('acceptRequest fires the resync at lastFetchPosition', () async {
        final bob = _card('b');
        final req = _request('r1', bob);
        final (:container, :mapApi, :map) = _resyncContainer(
          _FakeFriendsApi(incoming: [req]),
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        map.setPosition(lastFetch: _pos(51.5, -0.1));
        await container.read(friendGraphProvider.notifier).acceptRequest(req);
        await pumpEventQueue();

        expect(mapApi.calls.single.userId, 'b');
        expect(mapApi.calls.single.lat, 51.5);
        expect(mapApi.calls.single.lng, -0.1);
      });

      test(
        'falls back to sweepPosition when lastFetchPosition is null',
        () async {
          final bob = _card('b');
          final req = _request('r1', bob);
          final (:container, :mapApi, :map) = _resyncContainer(
            _FakeFriendsApi(incoming: [req]),
          );
          addTearDown(container.dispose);

          await container.read(friendGraphProvider.future);
          map.setPosition(sweep: _pos(1, 2));
          await container
              .read(friendGraphProvider.notifier)
              .acceptRequest(req);
          await pumpEventQueue();

          expect(mapApi.calls.single.lat, 1);
          expect(mapApi.calls.single.lng, 2);
        },
      );

      test(
        'both lastFetchPosition and sweepPosition null skips the call entirely',
        () async {
          final bob = _card('b');
          final req = _request('r1', bob);
          final (:container, :mapApi, :map) = _resyncContainer(
            _FakeFriendsApi(incoming: [req]),
          );
          addTearDown(container.dispose);

          await container.read(friendGraphProvider.future);
          await container
              .read(friendGraphProvider.notifier)
              .acceptRequest(req);
          await pumpEventQueue();

          expect(mapApi.calls, isEmpty);
        },
      );

      test('removeFriend fires the resync for the removed user id', () async {
        final alice = _card('a');
        final (:container, :mapApi, :map) = _resyncContainer(
          _FakeFriendsApi(friends: [alice]),
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        map.setPosition(lastFetch: _pos(51.5, -0.1));
        await container.read(friendGraphProvider.notifier).removeFriend('a');
        await pumpEventQueue();

        expect(mapApi.calls.single.userId, 'a');
      });

      test('declineRequest does not trigger a resync', () async {
        final bob = _card('b');
        final req = _request('r1', bob);
        final (:container, :mapApi, :map) = _resyncContainer(
          _FakeFriendsApi(incoming: [req]),
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        map.setPosition(lastFetch: _pos(51.5, -0.1));
        await container
            .read(friendGraphProvider.notifier)
            .declineRequest('r1');
        await pumpEventQueue();

        expect(mapApi.calls, isEmpty);
      });

      test('cancelRequest does not trigger a resync', () async {
        final alice = _card('a');
        final req = _request('r1', alice);
        final (:container, :mapApi, :map) = _resyncContainer(
          _FakeFriendsApi(outgoing: [req]),
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        map.setPosition(lastFetch: _pos(51.5, -0.1));
        await container.read(friendGraphProvider.notifier).cancelRequest('r1');
        await pumpEventQueue();

        expect(mapApi.calls, isEmpty);
      });

      test('a successful resync applies via applyFriendResync', () async {
        final bob = _card('b');
        final req = _request('r1', bob);
        final (:container, :mapApi, :map) = _resyncContainer(
          _FakeFriendsApi(incoming: [req]),
        );
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        map.setPosition(lastFetch: _pos(51.5, -0.1));
        await container.read(friendGraphProvider.notifier).acceptRequest(req);
        await pumpEventQueue();

        mapApi.completeNext(
          _deltaResult(
            baseTime: 5000,
            near: NearPointColumns(
              ids: ['p1'],
              lats: Float64List.fromList([51.5]),
              lngs: Float64List.fromList([-0.1]),
              scores: Int32List.fromList([0]),
              publishedAtTimestamps: Int64List.fromList([0]),
              flags: Uint8List.fromList([0]),
            ),
          ),
        );
        await pumpEventQueue();

        expect(container.read(mapDataProvider).near.ids, contains('p1'));
      });

      test(
        'a failing resync does not fail the mutation or the graph state',
        () async {
          final bob = _card('b');
          final req = _request('r1', bob);
          final (:container, :mapApi, :map) = _resyncContainer(
            _FakeFriendsApi(incoming: [req]),
          );
          addTearDown(container.dispose);

          await container.read(friendGraphProvider.future);
          map.setPosition(lastFetch: _pos(51.5, -0.1));
          await container
              .read(friendGraphProvider.notifier)
              .acceptRequest(req);
          await pumpEventQueue();

          mapApi.failNext(Exception('resync down'));
          await pumpEventQueue();

          final graph = container.read(friendGraphProvider).value!;
          expect(graph.friends.any((u) => u.id == 'b'), isTrue);
          expect(
            container.read(friendGraphProvider),
            isA<AsyncData<FriendGraph>>(),
          );
        },
      );
    });

    group('refresh()', () {
      test('first load fires no resync', () async {
        final alice = _card('a');
        final (:container, :mapApi, :map) = _resyncContainer(
          _FakeFriendsApi(friends: [alice]),
        );
        addTearDown(container.dispose);

        map.setPosition(lastFetch: _pos(51.5, -0.1));
        await container.read(friendGraphProvider.future);
        await pumpEventQueue();

        expect(mapApi.calls, isEmpty);
      });

      test('an appeared id fires a resync', () async {
        final alice = _card('a');
        final api = _FakeFriendsApi(friends: [alice]);
        final (:container, :mapApi, :map) = _resyncContainer(api);
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        map.setPosition(lastFetch: _pos(51.5, -0.1));

        // Simulates the other side's acceptance landing server-side, unknown
        // to this device until refresh() re-fetches.
        api._friends = [alice, _card('b')];
        await container.read(friendGraphProvider.notifier).refresh();
        await pumpEventQueue();

        expect(mapApi.calls.map((c) => c.userId), contains('b'));
      });

      test('a vanished id fires a resync', () async {
        final alice = _card('a');
        final bob = _card('b');
        final api = _FakeFriendsApi(friends: [alice, bob]);
        final (:container, :mapApi, :map) = _resyncContainer(api);
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        map.setPosition(lastFetch: _pos(51.5, -0.1));

        // Simulates being unfriended from the other side.
        api._friends = [alice];
        await container.read(friendGraphProvider.notifier).refresh();
        await pumpEventQueue();

        expect(mapApi.calls.map((c) => c.userId), contains('b'));
      });

      test('refresh after a local accept fires no extra resync', () async {
        final bob = _card('b');
        final req = _request('r1', bob);
        final api = _FakeFriendsApi(incoming: [req]);
        final (:container, :mapApi, :map) = _resyncContainer(api);
        addTearDown(container.dispose);

        await container.read(friendGraphProvider.future);
        map.setPosition(lastFetch: _pos(51.5, -0.1));
        await container.read(friendGraphProvider.notifier).acceptRequest(req);
        await pumpEventQueue();
        final callsAfterAccept = mapApi.calls.length;

        // The fake server already reflects the accepted friend by the time
        // refresh() re-fetches — the diff must see no change.
        api._friends = [bob];
        await container.read(friendGraphProvider.notifier).refresh();
        await pumpEventQueue();

        expect(mapApi.calls.length, callsAfterAccept);
      });

      test('a failed refresh keeps the prior state', () async {
        final alice = _card('a');
        final api = _FailingRefreshFriendsApi().._friends = [alice];
        final container = ProviderContainer(
          overrides: [friendsApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);

        final before = await container.read(friendGraphProvider.future);

        api.failNext = true;
        await container.read(friendGraphProvider.notifier).refresh();

        final after = container.read(friendGraphProvider).value!;
        expect(after.friends.map((u) => u.id), before.friends.map((u) => u.id));
      });
    });
  });
}
