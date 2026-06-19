import 'friend_request_view.dart';
import 'user_card.dart';

class FriendGraph {
  const FriendGraph({
    required this.friends,
    required this.incoming,
    required this.outgoing,
  });

  final List<UserCard> friends;
  final List<FriendRequestView> incoming;
  final List<FriendRequestView> outgoing;

  FriendGraph copyWith({
    List<UserCard>? friends,
    List<FriendRequestView>? incoming,
    List<FriendRequestView>? outgoing,
  }) =>
      FriendGraph(
        friends: friends ?? this.friends,
        incoming: incoming ?? this.incoming,
        outgoing: outgoing ?? this.outgoing,
      );
}
