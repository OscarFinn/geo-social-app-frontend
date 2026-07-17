import 'package:geo_social/core/models/signed_media.dart';

import 'relationship.dart';

class UserProfile {
  const UserProfile({
    required this.id,
    required this.username,
    this.displayName,
    this.avatar,
    this.bio,
    required this.friendCount,
    required this.postCount,
    required this.createdAt,
    required this.relationship,
  });

  final String id;
  final String username;
  final String? displayName;
  final SignedMedia? avatar;
  final String? bio;
  final int friendCount;
  final int postCount;
  final DateTime createdAt;
  final Relationship relationship;

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
        id: json['id'] as String,
        username: json['username'] as String,
        displayName: json['display_name'] as String?,
        avatar: json['avatar'] != null
            ? SignedMedia.fromJson(json['avatar'] as Map<String, dynamic>)
            : null,
        bio: json['bio'] as String?,
        friendCount: json['friend_count'] as int,
        postCount: json['post_count'] as int,
        createdAt: DateTime.parse(json['created_at'] as String),
        relationship:
            Relationship.fromJson(json['relationship'] as String),
      );
}
