import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import './detail_points_provider.dart';

// Chain internal — app code outside this file must not watch rankOrderProvider.

final rankOrderProvider = Provider.family<RankOrder?, ClusterSort>(
  (ref, sort) {
    final points = ref.watch(detailPointsProvider.select((s) => s.points));
    if (points.isEmpty) return null;
    return buildRankOrder(points, sort);
  },
  name: 'rankOrder',
);
