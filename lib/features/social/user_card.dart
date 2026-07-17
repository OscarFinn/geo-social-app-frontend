import 'package:geo_social/core/models/signed_media.dart';

class UserCard {
  const UserCard({
    required this.id,
    required this.username,
    this.displayName,
    this.avatar,
  });

  final String id;
  final String username;
  final String? displayName;
  final SignedMedia? avatar;

  factory UserCard.fromJson(Map<String, dynamic> json) => UserCard(
        id: json['id'] as String,
        username: json['username'] as String,
        displayName: json['display_name'] as String?,
        avatar: json['avatar'] != null
            ? SignedMedia.fromJson(json['avatar'] as Map<String, dynamic>)
            : null,
      );
}
