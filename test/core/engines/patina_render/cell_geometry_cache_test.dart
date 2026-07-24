import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show GroundPoint;
import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart';
import 'package:geo_social/core/engines/patina_render/cell_geometry_cache.dart';
import 'package:geo_social/core/engines/patina_render/packed_cell_geometry.dart';

/// Fixed quantisation frame for [_geometry] — its byte accounting doesn't
/// depend on the bbox's own values, only on buffer lengths, so one shared
/// bbox keeps every call comparable.
const _bbox = (minX: 0.0, minY: 0.0, maxX: 1.0, maxY: 1.0);

/// Builds a [CellGeometry] with a single ground-stratum feature of one ring
/// of [pointCount] vertices and everything else empty, so its
/// `byteSizeBytes` is exactly `4 * pointCount + 140`: a `Uint16List` coord
/// pair per vertex (4 bytes) plus one ring/feature/class-id `Int32List`
/// entry each (12 bytes) plus a 32-byte quantisation header on the ground
/// container (44 bytes), plus a bare 32-byte header on each of the three
/// empty containers (96 bytes) — real, computable bytes rather than a
/// mocked size.
CellGeometry _geometry(int pointCount) {
  final ring = <GroundPoint>[
    for (var i = 0; i < pointCount; i++) (mx: i * 0.01, my: i * 0.01),
  ];
  return CellGeometry(
    ground: PackedPolygons.fromFeatures([
      (classId: 0, rings: [ring]),
    ], bbox: _bbox),
    buildings: PackedPolygons.fromFeatures(const [], bbox: _bbox),
    roads: PackedLines.fromLines(const [], bbox: _bbox),
    waterways: PackedLines.fromLines(const [], bbox: _bbox),
  );
}

void main() {
  group('CellGeometryCache', () {
    test('hit returns the stored geometry, miss returns null', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      final geometry = _geometry(3);

      cache.put('a', geometry, tileVersion: 1);

      expect(cache.get('a', tileVersion: 1), same(geometry));
      expect(cache.get('missing', tileVersion: 1), isNull);
    });

    test('version mismatch removes the stale entry and misses', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      final geometry = _geometry(3);
      cache.put('a', geometry, tileVersion: 1);

      expect(cache.get('a', tileVersion: 2), isNull);
      expect(cache.length, 0);
      expect(cache.totalBytes, 0);
      // The stale entry is gone outright, not just reported once.
      expect(cache.get('a', tileVersion: 1), isNull);
    });

    test('a get bumps recency so pressure evicts the untouched entry', () {
      // 152 bytes per entry (pointCount 3); budget fits exactly two.
      final cache = CellGeometryCache(budgetBytes: 304);
      final a = _geometry(3);
      final b = _geometry(3);
      final c = _geometry(3);

      cache.put('a', a, tileVersion: 1);
      cache.put('b', b, tileVersion: 1);
      cache.get('a', tileVersion: 1); // touches a, b stays untouched
      cache.put('c', c, tileVersion: 1); // forces one eviction

      expect(cache.get('b', tileVersion: 1), isNull);
      expect(cache.get('a', tileVersion: 1), same(a));
      expect(cache.get('c', tileVersion: 1), same(c));
    });

    test('put-replace subtracts the old entry\'s bytes before adding', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      cache.put('a', _geometry(3), tileVersion: 1); // 152 bytes
      expect(cache.totalBytes, 152);

      cache.put('a', _geometry(5), tileVersion: 2); // 160 bytes
      expect(cache.totalBytes, 160);
      expect(cache.length, 1);
      expect(cache.get('a', tileVersion: 2), isNotNull);
    });

    test('eviction stops as soon as totalBytes is back at the budget', () {
      // 152 bytes per entry; budget fits exactly two, so the third insert
      // must evict only the one oldest entry, not both survivors.
      final cache = CellGeometryCache(budgetBytes: 304);
      cache.put('a', _geometry(3), tileVersion: 1);
      cache.put('b', _geometry(3), tileVersion: 1);
      cache.put('c', _geometry(3), tileVersion: 1);

      expect(cache.get('a', tileVersion: 1), isNull);
      expect(cache.get('b', tileVersion: 1), isNotNull);
      expect(cache.get('c', tileVersion: 1), isNotNull);
      expect(cache.totalBytes, 304);
      expect(cache.length, 2);
    });

    test('inserting exactly at the budget does not evict', () {
      final cache = CellGeometryCache(budgetBytes: 304);
      cache.put('a', _geometry(3), tileVersion: 1);
      cache.put('b', _geometry(3), tileVersion: 1);

      expect(cache.totalBytes, 304);
      expect(cache.length, 2);
      expect(cache.get('a', tileVersion: 1), isNotNull);
      expect(cache.get('b', tileVersion: 1), isNotNull);
    });

    test('an entry bigger than the whole budget is rejected, not stored', () {
      final cache = CellGeometryCache(budgetBytes: 160);
      cache.put('a', _geometry(3), tileVersion: 1); // 152 bytes, fits

      cache.put('big', _geometry(10), tileVersion: 1); // 180 bytes, too big

      expect(cache.get('big', tileVersion: 1), isNull);
      expect(cache.totalBytes, 152);
      expect(cache.length, 1);
    });

    test('sweep removes every entry whose id fails the predicate', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      cache.put('keep-1', _geometry(3), tileVersion: 1);
      cache.put('drop-1', _geometry(3), tileVersion: 1);
      cache.put('keep-2', _geometry(3), tileVersion: 1);

      cache.sweep((id) => id.startsWith('keep'));

      expect(cache.length, 2);
      expect(cache.totalBytes, 304);
      expect(cache.get('keep-1', tileVersion: 1), isNotNull);
      expect(cache.get('keep-2', tileVersion: 1), isNotNull);
      expect(cache.get('drop-1', tileVersion: 1), isNull);
    });

    test('resize down evicts LRU entries until back under the new budget', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      cache.put('a', _geometry(3), tileVersion: 1); // 152 bytes
      cache.put('b', _geometry(3), tileVersion: 1); // 152 bytes
      cache.get('a', tileVersion: 1); // touches a, b stays untouched
      cache.put('c', _geometry(3), tileVersion: 1); // 152 bytes, total 456

      cache.resize(304); // fits exactly two — b is the least recently used

      expect(cache.budgetBytes, 304);
      expect(cache.totalBytes, 304);
      expect(cache.get('b', tileVersion: 1), isNull);
      expect(cache.get('a', tileVersion: 1), isNotNull);
      expect(cache.get('c', tileVersion: 1), isNotNull);
    });

    test('resize up never evicts', () {
      final cache = CellGeometryCache(budgetBytes: 200);
      cache.put('a', _geometry(3), tileVersion: 1); // 152 bytes

      cache.resize(10000);

      expect(cache.budgetBytes, 10000);
      expect(cache.totalBytes, 152);
      expect(cache.get('a', tileVersion: 1), isNotNull);
    });

    test('resize to exactly totalBytes does not evict', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      cache.put('a', _geometry(3), tileVersion: 1); // 152 bytes

      cache.resize(152);

      expect(cache.totalBytes, 152);
      expect(cache.length, 1);
    });

    test('resize down to 0 evicts everything', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      cache.put('a', _geometry(3), tileVersion: 1);
      cache.put('b', _geometry(3), tileVersion: 1);

      cache.resize(0);

      expect(cache.totalBytes, 0);
      expect(cache.length, 0);
    });

    test('a subsequent put respects the resized budget', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      cache.put('a', _geometry(3), tileVersion: 1);
      cache.resize(152);

      cache.put('b', _geometry(3), tileVersion: 1); // forces a's eviction

      expect(cache.get('a', tileVersion: 1), isNull);
      expect(cache.get('b', tileVersion: 1), isNotNull);
      expect(cache.totalBytes, 152);
    });

    test('totalBytes and length track through a mixed sequence', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      expect(cache.totalBytes, 0);
      expect(cache.length, 0);

      cache.put('a', _geometry(3), tileVersion: 1); // +152
      expect(cache.totalBytes, 152);
      expect(cache.length, 1);

      cache.put('b', _geometry(5), tileVersion: 1); // +160
      expect(cache.totalBytes, 312);
      expect(cache.length, 2);

      cache.get('a', tileVersion: 2); // stale miss, -152
      expect(cache.totalBytes, 160);
      expect(cache.length, 1);

      cache.put('a', _geometry(3), tileVersion: 3); // +152
      expect(cache.totalBytes, 312);
      expect(cache.length, 2);

      cache.sweep((id) => id != 'b'); // -160
      expect(cache.totalBytes, 152);
      expect(cache.length, 1);
    });
  });
}
