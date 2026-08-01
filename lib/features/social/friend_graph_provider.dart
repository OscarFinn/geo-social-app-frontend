import 'package:flutter_riverpod/flutter_riverpod.dart';

import './friends_api.dart' as friends_api;
import './friend_graph.dart';
import './friend_request_view.dart';
import './relationship.dart';
import './user_card.dart';
import '../profile/me_profile_provider.dart';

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
    } catch (_) {
      ref.invalidateSelf();
      rethrow;
    }
  }

  // TODO: refresh map data once a scoped "friends' posts in this area" endpoint
  // exists. A friendship change alters server-computed visibility, but the
  // newly visible posts are old ones — neither /map/delta nor /map/stats
  // carries them, and the only tool the client has today is a teardown of the
  // whole map state, which costs the loaded disc. Until then the change lands
  // on the next GPS-triggered sweep.
  // seam: friendship changes fan out to the profile's own counts.
  void _invalidateAfterFriendshipChange() {
    ref.invalidate(meProfileProvider);
  }
}

// Kept-alive — session singleton (no autoDispose).
final friendGraphProvider =
    AsyncNotifierProvider<FriendGraphNotifier, FriendGraph>(
      FriendGraphNotifier.new,
      name: 'friendGraph',
    );
