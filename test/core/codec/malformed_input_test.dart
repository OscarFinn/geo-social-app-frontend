import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/codec/codec_error.dart';
import 'package:geo_social/core/codec/map_payload_decoder.dart';

import '../../support/codec_fixtures.dart';

/// One section-table entry, re-parsed independently of the real decoder so
/// tests can locate exact byte offsets to corrupt without hardcoding magic
/// numbers that would silently go stale if a fixture were regenerated.
class _Section {
  const _Section(
    this.tag,
    this.count,
    this.byteLength,
    this.tagOffset,
    this.bodyOffset,
  );
  final int tag;
  final int count;
  final int byteLength;
  final int tagOffset;
  final int bodyOffset;
}

List<_Section> _parseSectionTable(Uint8List bytes, int headerSize) {
  final view = ByteData.sublistView(bytes);
  var offset = headerSize;
  final sectionCount = view.getUint8(offset);
  offset += 1;
  final raw = <(int, int, int, int)>[];
  for (var i = 0; i < sectionCount; i++) {
    final tagOffset = offset;
    final tag = view.getUint8(offset);
    final count = view.getUint32(offset + 1, Endian.little);
    final byteLength = view.getUint32(offset + 5, Endian.little);
    raw.add((tag, count, byteLength, tagOffset));
    offset += 9;
  }
  var bodyOffset = offset;
  final sections = <_Section>[];
  for (final (tag, count, byteLength, tagOffset) in raw) {
    sections.add(_Section(tag, count, byteLength, tagOffset, bodyOffset));
    bodyOffset += byteLength;
  }
  return sections;
}

const _v4v5HeaderSize = 41; // version(1) + 4 f64 + baseTime i64

Uint8List _mutate(Uint8List original, int offset, List<int> newBytes) {
  final copy = Uint8List.fromList(original);
  copy.setRange(offset, offset + newBytes.length, newBytes);
  return copy;
}

List<int> _u32le(int value) =>
    (ByteData(4)..setUint32(0, value, Endian.little)).buffer.asUint8List();

void main() {
  final basic = loadCodecFixture('map_v4_basic');
  final singlePoint = loadCodecFixture('map_v4_single_point');

  group('malformed /map (v4) input', () {
    test('truncated header throws', () {
      final truncated = Uint8List.sublistView(basic.bytes, 0, 10);
      expect(() => decodeMap(truncated), throwsA(isA<MapCodecException>()));
    });

    test('truncated mid near-points column throws', () {
      // Header(41) + section table(1 + 2*9) = 60; NEAR_POINTS body runs to
      // 60 + 3*29 = 147, so a cut at 100 lands inside its id column.
      final truncated = Uint8List.sublistView(basic.bytes, 0, 100);
      expect(() => decodeMap(truncated), throwsA(isA<MapCodecException>()));
    });

    test('byte_len running past the buffer throws', () {
      final sections = _parseSectionTable(basic.bytes, _v4v5HeaderSize);
      final farCells = sections.firstWhere((s) => s.tag == sectionFarCells);
      // Claim 1000 friend ids that don't exist in the buffer.
      final inflated = farCells.count * 14 + 16 * 1000;
      final mutated = _mutate(
        basic.bytes,
        farCells.tagOffset + 5,
        _u32le(inflated),
      );
      expect(() => decodeMap(mutated), throwsA(isA<MapCodecException>()));
    });

    test('wrong version byte throws', () {
      final mutated = _mutate(basic.bytes, 0, [99]);
      expect(() => decodeMap(mutated), throwsA(isA<MapCodecException>()));
    });

    test('non-monotonic friend_off throws', () {
      final sections = _parseSectionTable(basic.bytes, _v4v5HeaderSize);
      final farCells = sections.firstWhere((s) => s.tag == sectionFarCells);
      // friend_off column starts after cell_id(8) + pulse(1) + patina(1)
      // per cell; corrupt the second cell's offset past the friend tail.
      final friendOffColumnStart = farCells.bodyOffset + farCells.count * 10;
      final mutated = _mutate(
        basic.bytes,
        friendOffColumnStart + 4,
        _u32le(0xffffffff),
      );
      expect(() => decodeMap(mutated), throwsA(isA<MapCodecException>()));
    });

    test('unknown section tag is skipped via byte_len, not an error', () {
      final sections = _parseSectionTable(singlePoint.bytes, _v4v5HeaderSize);
      final farCells = sections.firstWhere((s) => s.tag == sectionFarCells);
      // Guard that this exercises a real, non-trivial skip.
      expect(farCells.byteLength, greaterThan(0));
      final mutated = _mutate(singlePoint.bytes, farCells.tagOffset, [200]);

      final payload = decodeMap(mutated);

      expect(payload.far, isNull);
      expect(payload.near.ids, hasLength(1));
    });
  });

  group('/map/delta and /map/stats version validation', () {
    test('decodeMapDelta rejects a v4 payload', () {
      expect(
        () => decodeMapDelta(basic.bytes),
        throwsA(isA<MapCodecException>()),
      );
    });

    test('decodeMapStats rejects a v4 payload', () {
      expect(
        () => decodeMapStats(basic.bytes),
        throwsA(isA<MapCodecException>()),
      );
    });

    test('decodeMapStats rejects a truncated v6 header', () {
      final stats = loadCodecFixture('stats_v6_quiet');
      final truncated = Uint8List.sublistView(stats.bytes, 0, 5);
      expect(
        () => decodeMapStats(truncated),
        throwsA(isA<MapCodecException>()),
      );
    });
  });
}
