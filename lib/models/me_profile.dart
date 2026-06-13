class MeProfile {
  const MeProfile({
    required this.id,
    required this.username,
    required this.email,
    this.displayName,
    this.avatarUrl,
    this.bio,
    required this.friendCount,
    required this.postCount,
    required this.createdAt,
  });

  final String id;
  final String username;
  final String email;
  final String? displayName;
  final String? avatarUrl;
  final String? bio;
  final int friendCount;
  final int postCount;
  final DateTime createdAt;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MeProfile &&
          id == other.id &&
          username == other.username &&
          email == other.email &&
          displayName == other.displayName &&
          avatarUrl == other.avatarUrl &&
          bio == other.bio &&
          friendCount == other.friendCount &&
          postCount == other.postCount &&
          createdAt == other.createdAt;

  @override
  int get hashCode => Object.hash(
        id, username, email, displayName, avatarUrl, bio, friendCount,
        postCount, createdAt);

  factory MeProfile.fromJson(Map<String, dynamic> json) => MeProfile(
        id: json['id'] as String,
        username: json['username'] as String,
        email: json['email'] as String,
        displayName: json['display_name'] as String?,
        avatarUrl: json['avatar_url'] as String?,
        bio: json['bio'] as String?,
        friendCount: json['friend_count'] as int,
        postCount: json['post_count'] as int,
        createdAt: DateTime.parse(json['created_at'] as String),
      );
}
