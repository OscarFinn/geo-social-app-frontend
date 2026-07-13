import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

class NearPoint {
  const NearPoint({
    required this.id,
    required this.lat,
    required this.lng,
    required this.score,
    required this.publishedAt,
    required this.postType,
    required this.visibility,
    required this.isFriend,
    required this.isOwn,
    this.imageKey,
  });

  final String id;
  final double lat;
  final double lng;

  final int score;

  final DateTime publishedAt;
  final Visibility visibility;
  final bool isFriend;
  final bool isOwn;
  final PostType postType;
  final String? imageKey;

  factory NearPoint.fromColumns(NearPointColumns cols, int i) => NearPoint(
    id: cols.ids[i],
    lat: cols.lats[i],
    lng: cols.lngs[i],
    score: cols.scores[i],
    publishedAt: DateTime.fromMillisecondsSinceEpoch(
      cols.publishedAtTimestamps[i] * 1000,
      isUtc: true,
    ),
    postType: cols.postType(i),
    visibility: cols.visibility(i),
    isFriend: cols.isFriend(i),
    isOwn: cols.isOwn(i),
  );
}
