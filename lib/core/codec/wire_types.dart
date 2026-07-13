/// Decoded shapes produced by the `/map`, `/map/delta`, and `/map/stats`
/// binary decoders, plus `fromJson` factories used by the golden-fixture
/// tests to parse the JSON sidecars that describe each fixture's expected
/// decode. The `fromJson` factories are test support, not part of any
/// runtime JSON API — the wire format itself is binary.
library;

import 'dart:typed_data';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

/// The fixed header shared by `/map` (v4) and `/map/delta` (v5): a response
/// centre point plus the per-response coordinate scale factors needed to
/// expand [NearPointColumns]' `lat_off`/`lng_off` back into real coordinates.
/// `/map/stats` (v6) carries no positions and has its own, slimmer header —
/// see [MapStatsPayload.baseTime].
class MapWireHeader {
  const MapWireHeader({
    required this.version,
    required this.baseLat,
    required this.baseLng,
    required this.baseTime,
    required this.latScale,
    required this.lngScale,
  });
  final int version;
  final double baseLat;
  final double baseLng;
  final double latScale;
  final double lngScale;
  final int baseTime;

  /// Parses the `header` object of a fixture sidecar; `version` comes from
  /// the sidecar's top-level `version` field, not the header object itself.
  factory MapWireHeader.fromJson(
    Map<String, dynamic> json, {
    required int version,
  }) => MapWireHeader(
    version: version,
    baseLat: (json['baseLat'] as num).toDouble(),
    baseLng: (json['baseLng'] as num).toDouble(),
    baseTime: json['baseTime'] as int,
    latScale: (json['latScale'] as num).toDouble(),
    lngScale: (json['lngScale'] as num).toDouble(),
  );
}

/// A single readable post, reconstructed from one index across
/// [NearPointColumns]' parallel arrays (or parsed from a fixture sidecar).
class NearPointRow {
  const NearPointRow({
    required this.id,
    required this.isFriend,
    required this.isOwn,
    required this.lat,
    required this.lng,
    required this.postType,
    required this.publishedAtUnix,
    required this.score,
    required this.visibility,
  });
  final String id;
  final bool isFriend;
  final bool isOwn;
  final double lat;
  final double lng;
  final Enum postType;
  final int publishedAtUnix;
  final int score;
  final Enum visibility;

  factory NearPointRow.fromJson(Map<String, dynamic> json) => NearPointRow(
    id: json['id'] as String,
    isFriend: json['isFriend'] as bool,
    isOwn: json['isOwn'] as bool,
    lat: (json['lat'] as num).toDouble(),
    lng: (json['lng'] as num).toDouble(),
    postType: PostType.fromJson(json['postType'] as String),
    publishedAtUnix: json['publishedAtUnix'] as int,
    score: json['score'] as int,
    visibility: Visibility.fromJson(json['visibility'] as String),
  );

  /// Unpacks row [index] out of the column-major [columns], including
  /// splitting its single `flags` byte back into the four packed fields.
  factory NearPointRow.fromColumns(NearPointColumns columns, int index) {
    final flagByte = columns.flags[index];
    final isFriend = (flagByte & (1 << 0)) != 0;
    final isOwn = (flagByte & (1 << 1)) != 0;
    final visibilityInt = (flagByte >> 2) & 3;
    final postTypeInt = (flagByte >> 4) & 3;
    return NearPointRow(
      id: columns.ids[index],
      lat: columns.lats[index],
      lng: columns.lngs[index],
      score: columns.scores[index],
      publishedAtUnix: columns.publishedAtTimestamps[index],
      isFriend: isFriend,
      isOwn: isOwn,
      visibility: _visFromInt(visibilityInt),
      postType: _postTypeFromInt(postTypeInt),
    );
  }
}

/// `NEAR_POINTS` decoded as struct-of-arrays (typed-data columns) rather
/// than a `List<NearPointRow>`, so a large disc's worth of points doesn't
/// cost one boxed object per row per field.
class NearPointColumns {
  NearPointColumns({
    required this.ids,
    required this.lats,
    required this.lngs,
    required this.scores,
    required this.publishedAtTimestamps,
    required this.flags,
  });

  final List<String> ids;
  final Float64List lats;
  final Float64List lngs;
  final Int32List scores;
  final Int64List publishedAtTimestamps;
  final Uint8List flags;

  static final empty = NearPointColumns(
    ids: const [],
    lats: Float64List(0),
    lngs: Float64List(0),
    scores: Int32List(0),
    publishedAtTimestamps: Int64List(0),
    flags: Uint8List(0),
  );

  bool isFriend(int index) => (flags[index] & (1 << 0)) != 0;
  bool isOwn(int index) => (flags[index] & (1 << 1)) != 0;
  Visibility visibility(int index) => _visFromInt((flags[index] >> 2) & 3);
  PostType postType(int index) => _postTypeFromInt((flags[index] >> 4) & 3);

  int get length => ids.length;
  bool get isEmpty => ids.isEmpty;
  bool get isNotEmpty => ids.isNotEmpty;

  /// Row [index] unpacked to a [NearPointRow] — see
  /// [NearPointRow.fromColumns].
  NearPointRow operator [](int index) => NearPointRow.fromColumns(this, index);

  /// Builds a new [NearPointColumns] keeping only the rows for which [keep]
  /// returns true, preserving row order. Returns this same instance when
  /// every row passes, so callers can cheaply detect "nothing changed" via
  /// `identical`.
  NearPointColumns filterWhere(bool Function(int index) keep) {
    final keptIndices = <int>[];
    for (var i = 0; i < length; i++) {
      if (keep(i)) keptIndices.add(i);
    }
    if (keptIndices.length == length) return this;
    return _selectIndices(keptIndices);
  }

  /// Drops every row whose id is in [idsToRemove]. A thin, name-driven
  /// wrapper over [filterWhere] for the common "remove by id" case (e.g. a
  /// delta sweep's `removedPoints` section).
  NearPointColumns removeIds(Set<String> idsToRemove) {
    if (idsToRemove.isEmpty) return this;
    return filterWhere((i) => !idsToRemove.contains(ids[i]));
  }

  /// Merges [other]'s rows into this one by id: a row sharing an existing
  /// id overwrites every field of that row in place (order preserved), a
  /// row with a new id is appended in [other]'s order. Used both for a
  /// straight upsert (a delta sweep's `near` section) and, composed with
  /// [filterWhere], for a full sweep's per-band ring-replace.
  NearPointColumns upsertAll(NearPointColumns other) {
    if (other.isEmpty) return this;
    if (isEmpty) return other;

    final indexOfId = {for (var i = 0; i < length; i++) ids[i]: i};
    final appendJs = <int>[];
    for (var j = 0; j < other.length; j++) {
      if (!indexOfId.containsKey(other.ids[j])) appendJs.add(j);
    }

    final n = length + appendJs.length;
    final newIds = List<String>.filled(n, '');
    final newLats = Float64List(n);
    final newLngs = Float64List(n);
    final newScores = Int32List(n);
    final newPublished = Int64List(n);
    final newFlags = Uint8List(n);

    for (var i = 0; i < length; i++) {
      newIds[i] = ids[i];
      newLats[i] = lats[i];
      newLngs[i] = lngs[i];
      newScores[i] = scores[i];
      newPublished[i] = publishedAtTimestamps[i];
      newFlags[i] = flags[i];
    }

    void writeFromOther(int target, int j) {
      newIds[target] = other.ids[j];
      newLats[target] = other.lats[j];
      newLngs[target] = other.lngs[j];
      newScores[target] = other.scores[j];
      newPublished[target] = other.publishedAtTimestamps[j];
      newFlags[target] = other.flags[j];
    }

    for (var j = 0; j < other.length; j++) {
      final existing = indexOfId[other.ids[j]];
      if (existing != null) writeFromOther(existing, j);
    }
    for (var k = 0; k < appendJs.length; k++) {
      writeFromOther(length + k, appendJs[k]);
    }

    return NearPointColumns(
      ids: newIds,
      lats: newLats,
      lngs: newLngs,
      scores: newScores,
      publishedAtTimestamps: newPublished,
      flags: newFlags,
    );
  }

  NearPointColumns _selectIndices(List<int> indices) {
    final n = indices.length;
    final newIds = List<String>.filled(n, '');
    final newLats = Float64List(n);
    final newLngs = Float64List(n);
    final newScores = Int32List(n);
    final newPublished = Int64List(n);
    final newFlags = Uint8List(n);
    for (var j = 0; j < n; j++) {
      final i = indices[j];
      newIds[j] = ids[i];
      newLats[j] = lats[i];
      newLngs[j] = lngs[i];
      newScores[j] = scores[i];
      newPublished[j] = publishedAtTimestamps[i];
      newFlags[j] = flags[i];
    }
    return NearPointColumns(
      ids: newIds,
      lats: newLats,
      lngs: newLngs,
      scores: newScores,
      publishedAtTimestamps: newPublished,
      flags: newFlags,
    );
  }
}

/// One H3 cell's pulse/patina aggregate. `friendIds` is this cell's slice
/// of the CSR friend-id tail — already resolved by the decoder, callers
/// never see `friend_off`.
class FarCellRow {
  const FarCellRow({
    required this.cellId,
    required this.pulse,
    required this.patina,
    required this.friendIds,
  });
  final int cellId;
  final int pulse;
  final int patina;
  final List<String> friendIds;

  factory FarCellRow.fromJson(Map<String, dynamic> json) => FarCellRow(
    cellId: int.parse(json['cellId'] as String, radix: 16),
    pulse: json['pulse'] as int,
    patina: json['patina'] as int,
    friendIds: (json['friendIds'] as List).cast<String>(),
  );
}

/// A score update for a near point the client already holds — `/map/stats`'
/// slimmer alternative to a full [NearPointRow] when only the score changed.
class PointStatRow {
  const PointStatRow({required this.id, required this.score});
  final String id;
  final int score;

  factory PointStatRow.fromJson(Map<String, dynamic> json) =>
      PointStatRow(id: json['id'] as String, score: json['score'] as int);
}

/// Decoded `/map` (v4) response. `far` is null on expansion calls
/// (`inner > 0`), which omit `FAR_CELLS` entirely because the client already
/// holds the full far grid from the initial call — null here means "not
/// resent", not "empty"; do not clear held far cells on account of it.
class MapPayload {
  const MapPayload({required this.header, required this.near, this.far});
  final MapWireHeader header;
  final NearPointColumns near;
  final List<FarCellRow>? far;
}

/// Decoded `/map/delta` (v5) response. Section presence on this endpoint
/// tracks which call of the banded sweep produced it, not whether anything
/// changed — a null field means "this call didn't carry that section", never
/// "nothing happened". Interpreting that absence is the caller's job; see
/// `map_wire_format.md` §4 for which sections appear on which call.
class MapDeltaPayload {
  const MapDeltaPayload({
    required this.header,
    required this.near,
    this.removedPoints,
    this.far,
    this.removedCells,
  });
  final MapWireHeader header;
  final NearPointColumns near;
  final List<String>? removedPoints;
  final List<FarCellRow>? far;
  final List<String>? removedCells;
}

/// Decoded `/map/stats` (v6) response. Unlike [MapDeltaPayload], this
/// endpoint reconciles all three sections in every call, so a null field
/// here *does* mean "nothing changed" — the opposite presence convention
/// from `/map/delta`, per `map_wire_format.md` §5.
class MapStatsPayload {
  const MapStatsPayload({
    required this.baseTime,
    this.pointStats,
    this.far,
    this.removedCells,
  });
  final int baseTime;
  final List<PointStatRow>? pointStats;
  final List<FarCellRow>? far;
  final List<String>? removedCells;
}

// The wire encodes visibility/post_type as small ints in enum declaration
// order (see map_wire_format.md's flags-byte table) — there's no separate
// tag map to keep in sync, just this ordering assumption.
Visibility _visFromInt(int i) {
  return Visibility.values[i];
}

PostType _postTypeFromInt(int i) {
  return PostType.values[i];
}
