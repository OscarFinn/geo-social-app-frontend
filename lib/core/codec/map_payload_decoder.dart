/// Decoders for the three `/map` binary payloads (v4 full load, v5 delta,
/// v6 stats poll). Pure and Flutter-free by design — this only touches
/// `dart:typed_data` and the sibling codec files, so it can be unit tested
/// without a widget harness and reused outside the app if needed. The byte
/// layout this implements is authoritatively documented in the backend's
/// `docs/map_wire_format.md`; read that before changing section decoding.
library;

import 'byte_reader.dart';
import 'wire_types.dart';
import 'codec_error.dart';
import 'dart:typed_data';
import 'package:geo_social/core/models/near_point_columns.dart';

const int sectionNearPoints = 1;
const int sectionFarCells = 2;
const int sectionPointStats = 3;
const int sectionRemovedPoints = 4;
const int sectionRemovedCells = 5;

/// One row of the section table: which body follows, how many logical rows
/// it has, and its exact byte length (needed both to skip unknown tags and
/// to size the `FAR_CELLS` friend-id tail).
class SectionHeader {
  final int tag;
  final int rowCount;
  final int byteLength;

  const SectionHeader(this.tag, this.rowCount, this.byteLength);
}

List<SectionHeader> _decodeSections(ByteReader r) {
  final sectionCount = r.readU8();
  final List<SectionHeader> sections = [];
  for (int i = 0; i < sectionCount; i++) {
    sections.add(SectionHeader(r.readU8(), r.readU32(), r.readU32()));
  }
  return sections;
}

Never throwSectionLengthMismatch(String name, int endPos, int expectedEndPos) {
  throw MapCodecException(
    "Length mismatch when decoding $name: Expected finish at $expectedEndPos but finished at $endPos. Difference: ${endPos - expectedEndPos} bytes",
    endPos,
  );
}

/// Runs `decode` over section `s`'s body and confirms it consumed exactly
/// `s.byteLength` bytes — catches a decoder/spec mismatch (or a corrupt
/// `byte_len`) immediately instead of letting it silently misalign the
/// next section.
T _readSectionBody<T>(
  ByteReader r,
  SectionHeader s,
  String name,
  T Function(ByteReader r, int count, int byteLength) decode,
) {
  final startPos = r.position;
  final expectedEndPos = startPos + s.byteLength;
  final result = decode(r, s.rowCount, s.byteLength);
  final endPos = r.position;
  if (endPos != expectedEndPos) {
    throwSectionLengthMismatch(name, endPos, expectedEndPos);
  }
  return result;
}

/// Decodes a `GET /map` (v4, full load) response. `FAR_CELLS` is only
/// present on the initial call — see [MapPayload.far].
MapPayload decodeMap(Uint8List bytes) {
  final r = ByteReader(bytes);
  final h = _decodeCoordHeader(r);
  if (h.version != 4) {
    throw MapCodecException(
      'unexpected /map version byte: expected 4, got ${h.version}',
      r.position,
    );
  }
  final sections = _decodeSections(r);
  NearPointColumns? near;
  List<FarCellRow>? far;
  for (final s in sections) {
    switch (s.tag) {
      case sectionNearPoints:
        near = _readSectionBody(
          r,
          s,
          'near point columns',
          (r, count, _) => _decodeNearColumns(r, count, h),
        );
      case sectionFarCells:
        far = _readSectionBody(r, s, 'far cell rows', _decodeFarCells);
      default:
        r.skip(s.byteLength);
    }
  }
  if (near == null) throw MapCodecException('map payload missing NEAR_POINTS');
  return MapPayload(header: h, near: near, far: far);
}

/// Decodes a `GET /map/delta` (v5, banded sweep) response. Which sections
/// appear depends on which call in the sweep this is — an absent section
/// here means "this call doesn't carry that info", never "nothing
/// happened". See [MapDeltaPayload] for the full presence contract.
MapDeltaPayload decodeMapDelta(Uint8List bytes) {
  final r = ByteReader(bytes);
  final h = _decodeCoordHeader(r);
  if (h.version != 5) {
    throw MapCodecException(
      'unexpected /map/delta version byte: expected 5, got ${h.version}',
      r.position,
    );
  }
  final sections = _decodeSections(r);
  NearPointColumns? near;
  List<FarCellRow>? far;
  List<String>? removedPoints;
  List<String>? removedCells;
  for (final s in sections) {
    switch (s.tag) {
      case sectionNearPoints:
        near = _readSectionBody(
          r,
          s,
          'near point columns',
          (r, count, _) => _decodeNearColumns(r, count, h),
        );
      case sectionFarCells:
        far = _readSectionBody(r, s, 'far cell rows', _decodeFarCells);
      case sectionRemovedPoints:
        removedPoints = _readSectionBody(
          r,
          s,
          'removed point ids',
          (r, count, _) => _decodeRemovedPointIds(r, count),
        );
      case sectionRemovedCells:
        removedCells = _readSectionBody(
          r,
          s,
          'removed cell ids',
          (r, count, _) => _decodeRemovedCellIds(r, count),
        );
      default:
        r.skip(s.byteLength);
    }
  }
  if (near == null) {
    throw MapCodecException('map/delta payload missing NEAR_POINTS');
  }
  return MapDeltaPayload(
    header: h,
    near: near,
    far: far,
    removedPoints: removedPoints,
    removedCells: removedCells,
  );
}

/// Decodes a `GET /map/stats` (v6, value-only poll) response. Unlike v5,
/// every call here reconciles all three sections, so an absent section
/// means "nothing changed" — see [MapStatsPayload] for the full contract.
MapStatsPayload decodeMapStats(Uint8List bytes) {
  final r = ByteReader(bytes);
  final version = r.readU8();
  if (version != 6) {
    throw MapCodecException(
      'unexpected /map/stats version byte: expected 6, got $version',
      r.position,
    );
  }
  final baseTime = r.readI64();
  final sections = _decodeSections(r);
  List<PointStatRow>? pointStats;
  List<FarCellRow>? far;
  List<String>? removedCells;
  for (final s in sections) {
    switch (s.tag) {
      case sectionPointStats:
        pointStats = _readSectionBody(
          r,
          s,
          'point stats',
          (r, count, _) => _decodePointStats(r, count),
        );
      case sectionFarCells:
        far = _readSectionBody(r, s, 'far cell rows', _decodeFarCells);
      case sectionRemovedCells:
        removedCells = _readSectionBody(
          r,
          s,
          'removed cell ids',
          (r, count, _) => _decodeRemovedCellIds(r, count),
        );
      default:
        r.skip(s.byteLength);
    }
  }
  return MapStatsPayload(
    baseTime: baseTime,
    pointStats: pointStats,
    far: far,
    removedCells: removedCells,
  );
}

/// The header shape shared verbatim by `/map` and `/map/delta` — a centre
/// point plus per-response coordinate scales. Version validation is the
/// caller's job since the two endpoints expect different version bytes.
MapWireHeader _decodeCoordHeader(ByteReader r) {
  final version = r.readU8();
  final baseLat = r.readF64();
  final baseLng = r.readF64();
  final latScale = r.readF64();
  final lngScale = r.readF64();
  final baseTime = r.readI64();

  return MapWireHeader(
    version: version,
    baseLat: baseLat,
    baseLng: baseLng,
    latScale: latScale,
    lngScale: lngScale,
    baseTime: baseTime,
  );
}

NearPointColumns _decodeNearColumns(ByteReader r, int count, MapWireHeader h) {
  final ids = List<String>.generate(count, (_) => r.readUuid());

  final lats = Float64List(count);
  for (var i = 0; i < count; i++) {
    lats[i] = h.baseLat + r.readI16() / h.latScale;
  }
  final lngs = Float64List(count);
  for (var i = 0; i < count; i++) {
    lngs[i] = h.baseLng + r.readI16() / h.lngScale;
  }

  final scores = Int32List(count);
  for (var i = 0; i < count; i++) {
    scores[i] = r.readI32();
  }

  final pubUnix = Int64List(count);
  for (var i = 0; i < count; i++) {
    pubUnix[i] = h.baseTime - r.readU32();
  }

  final flags = Uint8List(count);
  for (var i = 0; i < count; i++) {
    flags[i] = r.readU8();
  }

  return NearPointColumns(
    ids: ids,
    lats: lats,
    lngs: lngs,
    scores: scores,
    publishedAtTimestamps: pubUnix,
    flags: flags,
  );
}

/// `FAR_CELLS` is CSR-encoded: four fixed-width columns, then a flat friend
/// tail sliced per cell by consecutive `friend_off` values. Shared verbatim
/// by all three endpoints.
List<FarCellRow> _decodeFarCells(ByteReader r, int count, int byteLength) {
  final cellIds = Uint64List(count);
  for (var i = 0; i < count; i++) {
    cellIds[i] = r.readU64();
  } //count * 8 bytes
  final pulses = Uint8List(count);
  for (var i = 0; i < count; i++) {
    pulses[i] = r.readU8();
  } //count * 1 bytes
  final patinas = Uint8List(count);
  for (var i = 0; i < count; i++) {
    patinas[i] = r.readU8();
  } //count * 1 bytes
  final friendOffs = Uint32List(count);
  for (var i = 0; i < count; i++) {
    friendOffs[i] = r.readU32();
  } //count * 4 bytes

  //count * (8 + 1 + 1 + 4) read prev
  //Therefore each remaining 16 byte section is a friend Uuid
  final totalFriendsRaw = byteLength - count * 14;
  if (totalFriendsRaw < 0 || totalFriendsRaw % 16 != 0) {
    throw MapCodecException(
      'far cells byte_len ($byteLength) inconsistent with count ($count)',
      r.position,
    );
  }
  final totalFriends = totalFriendsRaw ~/ 16;
  final friendsLookup = List<String>.generate(
    totalFriends,
    (_) => r.readUuid(),
  );
  return List<FarCellRow>.generate(count, (i) {
    //Compressed Sparse Row
    //
    final start = friendOffs[i];
    final end = (i + 1 < count) ? friendOffs[i + 1] : totalFriends;
    // friend_off must be non-decreasing and stay within the tail — a
    // violation means either a corrupt payload or a mismatched decoder,
    // and slicing past it would otherwise surface as an opaque RangeError.
    if (end < start || end > totalFriends) {
      throw MapCodecException(
        'far cell $i has invalid friend_off range [$start, $end)',
        r.position,
      );
    }
    final friendIds = friendsLookup.sublist(start, end);
    return FarCellRow(
      cellId: cellIds[i],
      pulse: pulses[i],
      patina: patinas[i],
      friendIds: friendIds,
    );
  });
}

List<PointStatRow> _decodePointStats(ByteReader r, int count) {
  final ids = List<String>.generate(count, (_) => r.readUuid());
  final scores = Int32List(count);
  for (var i = 0; i < count; i++) {
    scores[i] = r.readI32();
  }
  return List<PointStatRow>.generate(
    count,
    (i) => PointStatRow(id: ids[i], score: scores[i]),
  );
}

List<String> _decodeRemovedPointIds(ByteReader r, int count) =>
    List<String>.generate(count, (_) => r.readUuid());

// Cell ids elsewhere (FarCellRow.cellId) are decoded ints; removed-cell ids
// stay hex strings to match MapDeltaPayload/MapStatsPayload's declared
// List<String> field — those are cache-eviction keys, never arithmetic.
List<String> _decodeRemovedCellIds(ByteReader r, int count) =>
    List<String>.generate(count, (_) => r.readU64().toRadixString(16));
