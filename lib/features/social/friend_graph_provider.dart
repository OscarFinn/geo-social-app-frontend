import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import './friends_api.dart' as friends_api;
import './friend_graph.dart';
import './friend_request_view.dart';
import './relationship.dart';
import './user_card.dart';
// seam: social→map — a friendship change patches the map's own fetch state.
import '../map/map_fetch_provider.dart';
// seam: social→profile — a friendship change invalidates profile's counts.
import '../profile/me_profile_provider.dart';
import 'package:geo_social/core/observability/fault_log.dart';

abstract class FriendsApi {
  Future<List<UserCard>> getFriends();
  Future<List<FriendRequestView>> getIncoming();
  Future<List<FriendRequestView>> getOutgoing();
  Future<Relationship> sendRequest(String addresseeId);
  Future<void> acceptRequest(String requestId);
  Future<void> deleteRequest(String requestId);
  Future<void> removeFriend(String userId);
}

class _HttpFriendsApi implements FriendsApi {
  @override
  Future<List<UserCard>> getFriends() => friends_api.getFriends();

  @override
  Future<List<FriendRequestView>> getIncoming() =>
      friends_api.getIncomingRequests();

  @override
  Future<List<FriendRequestView>> getOutgoing() =>
      friends_api.getOutgoingRequests();

  @override
  Future<Relationship> sendRequest(String addresseeId) =>
      friends_api.sendRequest(addresseeId);

  @override
  Future<void> acceptRequest(String requestId) =>
      friends_api.acceptRequest(requestId);

  @override
  Future<void> deleteRequest(String requestId) =>
      friends_api.deleteRequest(requestId);

  @override
  Future<void> removeFriend(String userId) => friends_api.removeFriend(userId);
}

// Kept-alive — session singleton (no autoDispose).
final friendsApiProvider = Provider<FriendsApi>(
  (ref) => _HttpFriendsApi(),
  name: 'friendsApi',
);

class FriendGraphNotifier extends AsyncNotifier<FriendGraph> {
  @override
  Future<FriendGraph> build() async {
    final api = ref.read(friendsApiProvider);
    // Start all three in parallel before the first await.
    final friendsFuture = api.getFriends();
    final incomingFuture = api.getIncoming();
    final outgoingFuture = api.getOutgoing();
    return FriendGraph(
      friends: await friendsFuture,
      incoming: await incomingFuture,
      outgoing: await outgoingFuture,
    );
  }

  Future<void> sendRequest(UserCard user) async {
    try {
      final relationship = await ref
          .read(friendsApiProvider)
          .sendRequest(user.id);
      final current = state.value;
      if (current == null) return;
      switch (relationship) {
        case Relationship.requestSent:
          // Refetch outgoing to get the real request_id from the server.
          final outgoing = await ref.read(friendsApiProvider).getOutgoing();
          state = AsyncValue.data(current.copyWith(outgoing: outgoing));
        case Relationship.friends:
          // Both users sent at the same time → auto-accepted.
          state = AsyncValue.data(
            current.copyWith(friends: [...current.friends, user]),
          );
        case _:
          break;
      }
    } catch (_) {
      ref.invalidateSelf();
      rethrow;
    }
  }

  Future<void> acceptRequest(FriendRequestView request) async {
    try {
      await ref.read(friendsApiProvider).acceptRequest(request.requestId);
      final current = state.value;
      if (current == null) return;
      state = AsyncValue.data(
        current.copyWith(
          friends: [...current.friends, request.user],
          incoming: current.incoming
              .where((r) => r.requestId != request.requestId)
              .toList(),
        ),
      );
      _invalidateAfterFriendshipChange();
      _triggerMapResync(request.user.id);
    } catch (_) {
      ref.invalidateSelf();
      rethrow;
    }
  }

  Future<void> declineRequest(String requestId) async {
    try {
      await ref.read(friendsApiProvider).deleteRequest(requestId);
      final current = state.value;
      if (current == null) return;
      state = AsyncValue.data(
        current.copyWith(
          incoming: current.incoming
              .where((r) => r.requestId != requestId)
              .toList(),
        ),
      );
    } catch (_) {
      ref.invalidateSelf();
      rethrow;
    }
  }

  Future<void> cancelRequest(String requestId) async {
    try {
      await ref.read(friendsApiProvider).deleteRequest(requestId);
      final current = state.value;
      if (current == null) return;
      state = AsyncValue.data(
        current.copyWith(
          outgoing: current.outgoing
              .where((r) => r.requestId != requestId)
              .toList(),
        ),
      );
    } catch (_) {
      ref.invalidateSelf();
      rethrow;
    }
  }

  Future<void> removeFriend(String userId) async {
    try {
      await ref.read(friendsApiProvider).removeFriend(userId);
      final current = state.value;
      if (current == null) return;
      state = AsyncValue.data(
        current.copyWith(
          friends: current.friends.where((u) => u.id != userId).toList(),
        ),
      );
      _invalidateAfterFriendshipChange();
      _triggerMapResync(userId);
    } catch (_) {
      ref.invalidateSelf();
      rethrow;
    }
  }

  /// Re-fetches all three lists and replaces state; a failed refresh logs
  /// and keeps the prior state. When replacing an already-loaded graph, any
  /// friend id that appeared or vanished gets a map resync — changes made
  /// on the other side. A first load has nothing to diff against.
  Future<void> refresh() async {
    final previous = state.value;
    try {
      final api = ref.read(friendsApiProvider);
      final friendsFuture = api.getFriends();
      final incomingFuture = api.getIncoming();
      final outgoingFuture = api.getOutgoing();
      final next = FriendGraph(
        friends: await friendsFuture,
        incoming: await incomingFuture,
        outgoing: await outgoingFuture,
      );
      state = AsyncValue.data(next);
      if (previous != null) {
        final oldIds = {for (final u in previous.friends) u.id};
        final newIds = {for (final u in next.friends) u.id};
        for (final id in newIds.difference(oldIds)) {
          _triggerMapResync(id);
        }
        for (final id in oldIds.difference(newIds)) {
          _triggerMapResync(id);
        }
      }
    } catch (e, st) {
      faultLog.report(e, st, context: 'friendGraph.refresh');
    }
  }

  // seam: friendship changes fan out to the profile's own counts.
  void _invalidateAfterFriendshipChange() {
    ref.invalidate(meProfileProvider);
  }

  /// Fires the out-of-band map patch for a friendship change on [userId],
  /// at the map's own position (an in-flight sweep's origin counts). Both
  /// null means the map never loaded — its first sweep fetches with the
  /// current friend list, so there is nothing to patch.
  void _triggerMapResync(String userId) {
    final mapState = ref.read(mapDataProvider);
    final position = mapState.lastFetchPosition ?? mapState.sweepPosition;
    if (position == null) return;
    unawaited(_resync(userId, position));
  }

  Future<void> _resync(String userId, Position position) async {
    try {
      final result = await ref
          .read(mapApiProvider)
          .getFriendResync(
            userId: userId,
            lat: position.latitude,
            lng: position.longitude,
          );
      ref.read(mapDataProvider.notifier).applyFriendResync(result);
    } catch (e, st) {
      // Fire-and-forget: this must never fail the mutation that triggered
      // it. The next full sweep self-heals from whatever this missed.
      faultLog.report(e, st, context: 'friendGraph.resync');
    }
  }
}

// Kept-alive — session singleton (no autoDispose).
final friendGraphProvider =
    AsyncNotifierProvider<FriendGraphNotifier, FriendGraph>(
      FriendGraphNotifier.new,
      name: 'friendGraph',
    );
