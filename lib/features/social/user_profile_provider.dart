import 'package:flutter_riverpod/flutter_riverpod.dart';

import './users_api.dart' as users_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import './user_card.dart';
import './user_profile.dart';

// Single seam covering all /users/* calls. Shared by the three family providers.
abstract class UsersApi {
  Future<List<UserCard>> searchUsers(String q);
  Future<UserProfile> getUser(String id);
  Future<(List<Post>, Map<String, PostStats>)> getUserPosts(
    String id, {
    required double lat,
    required double lng,
    int limit,
    int offset,
  });
}

class _HttpUsersApi implements UsersApi {
  @override
  Future<List<UserCard>> searchUsers(String q) => users_api.searchUsers(q);

  @override
  Future<UserProfile> getUser(String id) => users_api.getUser(id);

  @override
  Future<(List<Post>, Map<String, PostStats>)> getUserPosts(
    String id, {
    required double lat,
    required double lng,
    int limit = 50,
    int offset = 0,
  }) => users_api.getUserPosts(
    id,
    lat: lat,
    lng: lng,
    limit: limit,
    offset: offset,
  );
}

final usersApiProvider = Provider<UsersApi>(
  (ref) => _HttpUsersApi(),
  name: 'usersApi',
);

// ── User profile (static data; relationship overlaid by relationshipProvider) ─

class UserProfileNotifier extends AsyncNotifier<UserProfile> {
  UserProfileNotifier(this._id);
  final String _id;

  @override
  Future<UserProfile> build() => ref.read(usersApiProvider).getUser(_id);
}

final userProfileProvider = AsyncNotifierProvider.autoDispose
    .family<UserProfileNotifier, UserProfile, String>(
      (id) => UserProfileNotifier(id),
      name: 'userProfile',
    );
