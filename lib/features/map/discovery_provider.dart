import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/discovery_cell.dart';
import 'package:geo_social/core/models/post_point.dart';
import './discovery_fetch_provider.dart';
import './detail_points_provider.dart';

/// Discovery clusters with readable points subtracted from their counts.
///
/// For each discovery cell, the count of readable [PostPoint]s in that r9 cell
/// is decremented from `post_count` (and `friend_count` for `is_friend` points).
/// Cells whose `post_count` reaches 0 are dropped entirely.
final discoveryProvider = Provider<AsyncValue<List<DiscoveryCell>>>(
  (ref) {
    final discoveryState = ref.watch(discoveryFetchProvider);
    final points = ref.watch(detailPointsProvider.select((s) => s.points));

    if (discoveryState.isLoading) return const AsyncLoading();

    return AsyncData(_dedup(discoveryState.clusters, points));
  },
  name: 'discovery',
);

List<DiscoveryCell> _dedup(
  List<DiscoveryCell> clusters,
  List<PostPoint> readablePoints,
) {
  final postDeltas = <String, int>{};
  final friendDeltas = <String, int>{};
  for (final p in readablePoints) {
    postDeltas[p.cell] = (postDeltas[p.cell] ?? 0) + 1;
    if (p.isFriend) {
      friendDeltas[p.cell] = (friendDeltas[p.cell] ?? 0) + 1;
    }
  }

  final result = <DiscoveryCell>[];
  for (final c in clusters) {
    final postCount = (c.postCount - (postDeltas[c.cellId] ?? 0)).clamp(0, c.postCount);
    if (postCount == 0) continue;
    final friendCount =
        (c.friendCount - (friendDeltas[c.cellId] ?? 0)).clamp(0, c.friendCount);
    result.add(DiscoveryCell(
      cellId: c.cellId,
      postCount: postCount,
      friendCount: friendCount,
      lat: c.lat,
      lng: c.lng,
    ));
  }
  return result;
}
