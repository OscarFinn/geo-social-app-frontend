import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';
// seam: social→map — reuses the map's own near-radius constant.
import '../map/map_fetch_provider.dart' show kNearRadius;
import './user_profile_provider.dart';

class UserPostsNotifier extends AsyncNotifier<List<Post>> {
  UserPostsNotifier(this._userId);
  final String _userId;

  @override
  Future<List<Post>> build() async {
    final pos = ref.read(locationProvider).value;
    if (pos == null) return const [];
    final (posts, stats) = await ref
        .read(usersApiProvider)
        .getUserPosts(_userId, lat: pos.latitude, lng: pos.longitude);
    for (final entry in stats.entries) {
      ref.read(postStatsProvider(entry.key).notifier).seed(entry.value);
    }
    final sorted = List<Post>.from(posts)
      ..sort((a, b) {
        final aDist = Geolocator.distanceBetween(
          pos.latitude,
          pos.longitude,
          a.lat,
          a.lng,
        );
        final bDist = Geolocator.distanceBetween(
          pos.latitude,
          pos.longitude,
          b.lat,
          b.lng,
        );
        final aIn = aDist <= kNearRadius;
        final bIn = bDist <= kNearRadius;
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
