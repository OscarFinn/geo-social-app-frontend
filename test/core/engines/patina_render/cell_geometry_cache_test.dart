import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show GroundPoint;
import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart';
import 'package:geo_social/core/engines/patina_render/cell_geometry_cache.dart';
import 'package:geo_social/core/engines/patina_render/packed_cell_geometry.dart';

/// Builds a [CellGeometry] with a single ground-stratum feature of one ring
/// of [pointCount] vertices and everything else empty, so its
/// `byteSizeBytes` is exactly `16 * pointCount + 12` (a `Float64List` coord
/// pair per vertex plus one ring/feature/class-id `Int32List` entry each) —
/// real, computable bytes rather than a mocked size.
CellGeometry _geometry(int pointCount) {
  final ring = <GroundPoint>[
    for (var i = 0; i < pointCount; i++) (mx: i * 0.01, my: i * 0.01),
  ];
  return CellGeometry(
    ground: PackedPolygons.fromFeatures([
      (classId: 0, rings: [ring]),
    ]),
    buildings: PackedPolygons.fromFeatures(const []),
    roads: PackedLines.fromLines(const []),
    waterways: PackedLines.fromLines(const []),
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
      // 60 bytes per entry (pointCount 3); budget fits exactly two.
      final cache = CellGeometryCache(budgetBytes: 120);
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
      cache.put('a', _geometry(3), tileVersion: 1); // 60 bytes
      expect(cache.totalBytes, 60);

      cache.put('a', _geometry(5), tileVersion: 2); // 92 bytes
      expect(cache.totalBytes, 92);
      expect(cache.length, 1);
      expect(cache.get('a', tileVersion: 2), isNotNull);
    });

    test('eviction stops as soon as totalBytes is back at the budget', () {
      // 60 bytes per entry; budget fits exactly two, so the third insert
      // must evict only the one oldest entry, not both survivors.
      final cache = CellGeometryCache(budgetBytes: 150);
      cache.put('a', _geometry(3), tileVersion: 1);
      cache.put('b', _geometry(3), tileVersion: 1);
      cache.put('c', _geometry(3), tileVersion: 1);

      expect(cache.get('a', tileVersion: 1), isNull);
      expect(cache.get('b', tileVersion: 1), isNotNull);
      expect(cache.get('c', tileVersion: 1), isNotNull);
      expect(cache.totalBytes, 120);
      expect(cache.length, 2);
    });

    test('inserting exactly at the budget does not evict', () {
      final cache = CellGeometryCache(budgetBytes: 120);
      cache.put('a', _geometry(3), tileVersion: 1);
      cache.put('b', _geometry(3), tileVersion: 1);

      expect(cache.totalBytes, 120);
      expect(cache.length, 2);
      expect(cache.get('a', tileVersion: 1), isNotNull);
      expect(cache.get('b', tileVersion: 1), isNotNull);
    });

    test('an entry bigger than the whole budget is rejected, not stored', () {
      final cache = CellGeometryCache(budgetBytes: 100);
      cache.put('a', _geometry(3), tileVersion: 1); // 60 bytes, fits

      cache.put('big', _geometry(10), tileVersion: 1); // 172 bytes, too big

      expect(cache.get('big', tileVersion: 1), isNull);
      expect(cache.totalBytes, 60);
      expect(cache.length, 1);
    });

    test('sweep removes every entry whose id fails the predicate', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      cache.put('keep-1', _geometry(3), tileVersion: 1);
      cache.put('drop-1', _geometry(3), tileVersion: 1);
      cache.put('keep-2', _geometry(3), tileVersion: 1);

      cache.sweep((id) => id.startsWith('keep'));

      expect(cache.length, 2);
      expect(cache.totalBytes, 120);
      expect(cache.get('keep-1', tileVersion: 1), isNotNull);
      expect(cache.get('keep-2', tileVersion: 1), isNotNull);
      expect(cache.get('drop-1', tileVersion: 1), isNull);
    });

    test('totalBytes and length track through a mixed sequence', () {
      final cache = CellGeometryCache(budgetBytes: 1000);
      expect(cache.totalBytes, 0);
      expect(cache.length, 0);

      cache.put('a', _geometry(3), tileVersion: 1); // +60
      expect(cache.totalBytes, 60);
      expect(cache.length, 1);

      cache.put('b', _geometry(5), tileVersion: 1); // +92
      expect(cache.totalBytes, 152);
      expect(cache.length, 2);

      cache.get('a', tileVersion: 2); // stale miss, -60
      expect(cache.totalBytes, 92);
      expect(cache.length, 1);

      cache.put('a', _geometry(3), tileVersion: 3); // +60
      expect(cache.totalBytes, 152);
      expect(cache.length, 2);

      cache.sweep((id) => id != 'b'); // -92
      expect(cache.totalBytes, 60);
      expect(cache.length, 1);
    });
  });
}
