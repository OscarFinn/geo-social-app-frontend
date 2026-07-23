import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';

void main() {
  group('mercatorXFraction / mercatorYFraction', () {
    test('known values at the equator and prime meridian', () {
      expect(mercatorXFraction(0), closeTo(0.5, 1e-12));
      expect(mercatorYFraction(0), closeTo(0.5, 1e-12));
    });

    test('known value for a London-ish longitude', () {
      expect(mercatorXFraction(-0.12), closeTo(0.49966666666666665, 1e-12));
    });

    test('known value for a London-ish latitude', () {
      expect(mercatorYFraction(51.5), closeTo(0.33255854549312014, 1e-9));
    });

    test('southern latitudes mirror northern ones about 0.5', () {
      expect(
        mercatorYFraction(-51.5),
        closeTo(1 - mercatorYFraction(51.5), 1e-9),
      );
    });
  });

  group('latDegFromMercatorYFraction', () {
    test('round-trips a spread of latitudes through mercatorYFraction', () {
      for (final lat in [0.0, 51.5, -33.9, 89.0, -89.0]) {
        final back = latDegFromMercatorYFraction(mercatorYFraction(lat));
        expect(back, closeTo(lat, 1e-6));
      }
    });
  });

  group('MercatorBox', () {
    test('forLatLngBox maps its own corners to the bitmap edges', () {
      final box = MercatorBox.forLatLngBox(
        minLat: 51.49,
        maxLat: 51.51,
        minLng: -0.13,
        maxLng: -0.11,
        bitmapSizePx: 2048,
      );
      // West/south corner -> (0, bitmapSize); east/north corner -> (bitmapSize, 0).
      expect(box.latLngPxX(-0.13), closeTo(0, 1e-6));
      expect(box.latLngPxX(-0.11), closeTo(2048, 1e-6));
      expect(box.latLngPxY(51.51), closeTo(0, 1e-6));
      expect(box.latLngPxY(51.49), closeTo(2048, 1e-6));
    });

    test('the box centre maps to the bitmap centre', () {
      final box = MercatorBox.forLatLngBox(
        minLat: 51.49,
        maxLat: 51.51,
        minLng: -0.13,
        maxLng: -0.11,
        bitmapSizePx: 1000,
      );
      expect(box.latLngPxX(-0.12), closeTo(500, 1e-6));
    });
  });

  group('tilesForBox', () {
    test('known tile at zoom 14 for a London-ish point', () {
      final tiles = tilesForBox(
        minLat: 51.5,
        maxLat: 51.5,
        minLng: -0.12,
        maxLng: -0.12,
        tileZoom: 14,
      );
      expect(tiles, [(x: 8186, y: 5448)]);
    });

    test('enumerates every tile touching a multi-tile box', () {
      // z2's y=0/y=1 boundary sits at lat≈66.513 (my=0.25) and y=1/y=2 at
      // the equator (my=0.5); x=0/x=1 at lng=-90. This box straddles both,
      // covering all 4 corner tiles.
      final tiles = tilesForBox(
        minLat: 1,
        maxLat: 80,
        minLng: -179,
        maxLng: -1,
        tileZoom: 2,
      ).toSet();
      expect(tiles, {(x: 0, y: 0), (x: 0, y: 1), (x: 1, y: 0), (x: 1, y: 1)});
    });

    test(
      'a point exactly on a tile boundary belongs to the tile to its east',
      () {
        // mercatorXFraction(-90) * 4 == 1.0 exactly at z2 — the boundary
        // between tile x=0 and x=1.
        expect(tileXAt(-90, 2), 1);
        expect(tileXAt(-90.0001, 2), 0);
      },
    );
  });

  group('TileFrame', () {
    test('projects a tile-local point into global mercator fraction', () {
      // Tile (0,0) at zoom 1 spans mx/my [0, 0.5], so tile-local
      // (localX, localY) maps to (localX/extent, localY/extent) * 0.5 with
      // no offset from the tile's own placement — box-independent, unlike
      // the old bitmap-px TileFrame.
      final frame = TileFrame(tileX: 0, tileY: 0, tileZoom: 1, extent: 10);
      expect(frame.mxFraction(5), closeTo(0.25, 1e-9));
      expect(frame.myFraction(5), closeTo(0.25, 1e-9));
      expect(frame.mxFraction(0), closeTo(0, 1e-9));
      expect(frame.mxFraction(10), closeTo(0.5, 1e-9));
    });

    test('a tile placed off the grid origin offsets correctly', () {
      // Tile (1,0) at zoom 1 spans mx [0.5, 1.0] — half the global plane
      // away from tile (0,0), so its local origin lands at mx=0.5, not 0.
      final frame = TileFrame(tileX: 1, tileY: 0, tileZoom: 1, extent: 10);
      expect(frame.mxFraction(0), closeTo(0.5, 1e-9));
      expect(frame.mxFraction(10), closeTo(1.0, 1e-9));
    });
  });

  group('tileLatLngBounds', () {
    test('the whole world at zoom 0', () {
      final b = tileLatLngBounds(zoom: 0, x: 0, y: 0);
      expect(b.minLng, closeTo(-180, 1e-9));
      expect(b.maxLng, closeTo(180, 1e-9));
      expect(b.maxLat, closeTo(85.0511287798, 1e-6));
      expect(b.minLat, closeTo(-85.0511287798, 1e-6));
    });

    test('a known tile at zoom 14 for a London-ish point', () {
      // Same tile tilesForBox's own test above resolves this point to.
      final b = tileLatLngBounds(zoom: 14, x: 8186, y: 5448);
      expect(tileXAt((b.minLng + b.maxLng) / 2, 14), 8186);
      expect(tileYAt((b.minLat + b.maxLat) / 2, 14), 5448);
    });

    test('adjacent tiles share an edge exactly', () {
      final a = tileLatLngBounds(zoom: 5, x: 3, y: 3);
      final b = tileLatLngBounds(zoom: 5, x: 4, y: 3);
      expect(a.maxLng, closeTo(b.minLng, 1e-9));

      final north = tileLatLngBounds(zoom: 5, x: 3, y: 2);
      expect(a.maxLat, closeTo(north.minLat, 1e-9));
    });

    test('a coarser tile exactly contains its children\'s bounds', () {
      final parent = tileLatLngBounds(zoom: 4, x: 5, y: 5);
      for (var dx = 0; dx < 2; dx++) {
        for (var dy = 0; dy < 2; dy++) {
          final child = tileLatLngBounds(zoom: 5, x: 10 + dx, y: 10 + dy);
          expect(child.minLng, greaterThanOrEqualTo(parent.minLng - 1e-9));
          expect(child.maxLng, lessThanOrEqualTo(parent.maxLng + 1e-9));
          expect(child.minLat, greaterThanOrEqualTo(parent.minLat - 1e-9));
          expect(child.maxLat, lessThanOrEqualTo(parent.maxLat + 1e-9));
        }
      }
    });
  });

  group('MercatorBox.groundWidthMetres', () {
    test(
      'matches the equirectangular ground-distance formula at the box centre',
      () {
        final box = MercatorBox.forLatLngBox(
          minLat: 51.49,
          maxLat: 51.51,
          minLng: -0.13,
          maxLng: -0.11,
          bitmapSizePx: 2048,
        );
        // Computed independently from the same lng span and centre latitude.
        expect(box.groundWidthMetres, closeTo(1385.960213872189, 1e-3));
      },
    );
  });
}
