/// `NEAR_POINTS` decoded as struct-of-arrays (typed-data columns) rather
/// than a `List<NearPointRow>`, so a large disc's worth of points doesn't
/// cost one boxed object per row per field.
library;

import 'dart:typed_data';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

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

// The wire encodes visibility/post_type as small ints in enum declaration
// order (see map_wire_format.md's flags-byte table) — there's no separate
// tag map to keep in sync, just this ordering assumption.
Visibility _visFromInt(int i) {
  return Visibility.values[i];
}

PostType _postTypeFromInt(int i) {
  return PostType.values[i];
}
