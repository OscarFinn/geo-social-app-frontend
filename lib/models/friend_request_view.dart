import 'user_card.dart';

class FriendRequestView {
  const FriendRequestView({
    required this.requestId,
    required this.createdAt,
    required this.user,
  });

  final String requestId;
  final DateTime createdAt;
  final UserCard user;

  factory FriendRequestView.fromJson(Map<String, dynamic> json) =>
      FriendRequestView(
        requestId: json['request_id'] as String,
        createdAt: DateTime.parse(json['created_at'] as String),
        user: UserCard.fromJson(json['user'] as Map<String, dynamic>),
      );
}
