import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../../api/users_api.dart' as users_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import '../../models/user_card.dart';
import '../../models/user_profile.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';
import 'readable_points_provider.dart' show kReadableRadiusMetres;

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
  }) =>
      users_api.getUserPosts(id, lat: lat, lng: lng, limit: limit, offset: offset);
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

// ── User search ───────────────────────────────────────────────────────────────

class UserSearchNotifier extends AsyncNotifier<List<UserCard>> {
  UserSearchNotifier(this._query);
  final String _query;

  @override
  Future<List<UserCard>> build() async {
    if (_query.trim().isEmpty) return const [];
    return ref.read(usersApiProvider).searchUsers(_query);
  }
}

final userSearchProvider = AsyncNotifierProvider.autoDispose
    .family<UserSearchNotifier, List<UserCard>, String>(
  (q) => UserSearchNotifier(q),
  name: 'userSearch',
);

// ── User posts (500 m-geofenced) ──────────────────────────────────────────────

class UserPostsNotifier extends AsyncNotifier<List<Post>> {
  UserPostsNotifier(this._userId);
  final String _userId;

  @override
  Future<List<Post>> build() async {
    final pos = ref.read(locationProvider).value;
    if (pos == null) return const [];
    final (posts, stats) = await ref.read(usersApiProvider).getUserPosts(
          _userId,
          lat: pos.latitude,
          lng: pos.longitude,
        );
    for (final entry in stats.entries) {
      ref.read(postStatsProvider(entry.key).notifier).seed(entry.value);
    }
    final sorted = List<Post>.from(posts)
      ..sort((a, b) {
        final aDist = Geolocator.distanceBetween(
            pos.latitude, pos.longitude, a.lat, a.lng);
        final bDist = Geolocator.distanceBetween(
            pos.latitude, pos.longitude, b.lat, b.lng);
        final aIn = aDist <= kReadableRadiusMetres;
        final bIn = bDist <= kReadableRadiusMetres;
        if (aIn == bIn) return 0;
        return aIn ? -1 : 1;
      });
    return sorted;
  }
}

final userPostsProvider = AsyncNotifierProvider.autoDispose
    .family<UserPostsNotifier, List<Post>, String>(
  (userId) => UserPostsNotifier(userId),
  name: 'userPosts',
);
