import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/patina_render/cell_bounds.dart';

/// A real res-9 H3 cell boundary near central London, captured live from
/// `h3_flutter` on a device build (H3Factory().load().cellToBoundary at
/// resolution 9) — `flutter test` can't call h3 itself (see the lot's
/// conflict report), so this is lifted-in data, not derived at test time.
/// Flat `[lat0, lng0, ...]`, H3 vertex order, not closed — FarCell.boundary's
/// own convention.
final Float64List _londonCellBoundary = Float64List.fromList([
  51.5095886035796,
  -0.1261431452409738,
  51.50860833818007,
  -0.12823467913923992,
  51.50686121771753,
  -0.1278009411353196,
  51.50609438318915,
  -0.1252758259782638,
  51.50707462801023,
  -0.12318438649663221,
  51.50882172793672,
  -0.12361796775579137,
]);

void main() {
  group('cellBoundaryToMercator', () {
    test('projects every vertex, preserving count and order', () {
      final ring = cellBoundaryToMercator(_londonCellBoundary);
      expect(ring, hasLength(6));

      // Computed independently from the same lat/lng pairs via the
      // production mercator formulas.
      const expected = [
        (mx: 0.49964960237433065, my: 0.332515754832823),
        (mx: 0.49964379255794655, my: 0.3325201298354796),
        (mx: 0.4996449973857352, my: 0.3325279271400579),
        (mx: 0.49965201159450484, my: 0.33253134938686757),
        (mx: 0.49965782114862045, my: 0.3325269747174394),
        (mx: 0.4996566167562339, my: 0.33251917746799253),
      ];
      for (var i = 0; i < expected.length; i++) {
        expect(ring[i].mx, closeTo(expected[i].mx, 1e-12));
        expect(ring[i].my, closeTo(expected[i].my, 1e-12));
      }
    });

    test('an empty boundary projects to an empty ring', () {
      expect(cellBoundaryToMercator(Float64List(0)), isEmpty);
    });
  });

  group('tilesForCellBoundary', () {
    const n = 16384.0; // 2^14

    test('a ring interior to one tile returns exactly that tile', () {
      const ring = [
        (mx: 100.3 / n, my: 100.3 / n),
        (mx: 100.7 / n, my: 100.3 / n),
        (mx: 100.7 / n, my: 100.7 / n),
        (mx: 100.3 / n, my: 100.7 / n),
      ];
      final tiles = tilesForCellBoundary(ring, tileZoom: 14);
      expect(tiles, [(x: 100, y: 100)]);
    });

    test('a ring straddling a tile boundary returns both tiles', () {
      const ring = [
        (mx: 100.7 / n, my: 100.3 / n),
        (mx: 101.3 / n, my: 100.3 / n),
        (mx: 101.3 / n, my: 100.7 / n),
        (mx: 100.7 / n, my: 100.7 / n),
      ];
      final tiles = tilesForCellBoundary(ring, tileZoom: 14).toSet();
      expect(tiles, {(x: 100, y: 100), (x: 101, y: 100)});
    });

    test('the real London cell boundary resolves to real z14 tiles', () {
      final ring = cellBoundaryToMercator(_londonCellBoundary);
      final tiles = tilesForCellBoundary(ring, tileZoom: 14).toSet();
      // Same x=8186 tile mercator_grid_test.dart's own London-ish point
      // resolves to; this cell's boundary straddles the y=5447/5448 row
      // boundary, so both rows are expected.
      expect(tiles, {(x: 8186, y: 5447), (x: 8186, y: 5448)});
    });
  });
}
