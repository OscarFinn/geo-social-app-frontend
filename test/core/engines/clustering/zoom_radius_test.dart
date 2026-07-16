import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

void main() {
  group('metresPerPixel', () {
    group('given zoom 0 at the equator', () {
      test('when computed, then it is the full ground resolution constant', () {
        // earthCircumference / 256 = 40075016.686 / 256 ≈ 156543.03 m/px.
        expect(metresPerPixel(0, 0), closeTo(156543.03, 0.01));
      });
    });

    group('given each zoom level increase', () {
      test('when computed, then ground resolution halves', () {
        expect(metresPerPixel(11, 0), closeTo(metresPerPixel(10, 0) / 2, 1e-6));
      });
    });

    group('given a non-equatorial latitude', () {
      test('when computed, then it is scaled by cos(lat)', () {
        const lat = 51.5;
        expect(
          metresPerPixel(10, lat),
          closeTo(metresPerPixel(10, 0) * cos(lat * pi / 180), 1e-6),
        );
      });
    });
  });

  group('absorptionRadiusMetres', () {
    group('given a pixel radius at a zoom and latitude', () {
      test('when computed, then it is pixels times metres-per-pixel', () {
        expect(
          absorptionRadiusMetres(64, 14, 51.5),
          closeTo(64 * metresPerPixel(14, 51.5), 1e-6),
        );
      });
    });
  });

  group('generateBinBoundaries', () {
    test(
      'production endpoints (max 8000, min 62.5, ratio 2) reproduce the '
      "table's 8 values",
      () {
        expect(
          generateBinBoundaries(maxMetres: 8000, minMetres: 62.5, ratio: 2),
          [8000.0, 4000.0, 2000.0, 1000.0, 500.0, 250.0, 125.0, 62.5],
        );
      },
    );

    test('a different ratio and endpoints produce the right chain', () {
      // 810 / 3 / 3 / 3 / 3 = 10 — an exact chain, no floating-point drift.
      expect(
        generateBinBoundaries(maxMetres: 810, minMetres: 10, ratio: 3),
        [810.0, 270.0, 90.0, 30.0, 10.0],
      );
    });

    test(
      'includes minMetres despite floating-point drift from repeated division',
      () {
        // 8000 / 3^6 ≈ 10.973936899862826. Six repeated /3 steps land ~3.55e-15
        // short of this due to binary rounding, so without the epsilon
        // tolerance the last boundary would be dropped (verified empirically).
        final trueMin = 8000 / pow(3, 6);
        final boundaries = generateBinBoundaries(
          maxMetres: 8000,
          minMetres: trueMin,
          ratio: 3,
        );
        expect(boundaries, hasLength(7));
        expect(boundaries.last, closeTo(trueMin, 1e-9));
      },
    );
  });

  group('bin range', () {
    test('kMaxZoomBin derives from the production table length', () {
      expect(kMaxZoomBin, kMinZoomBin + kClusterBinBoundariesMetres.length);
      // Pinned: today's endpoints/ratio must still yield 21, unchanged from
      // the old hardcoded value.
      expect(kMaxZoomBin, 21);
    });

    test(
      "binForDistance's finest reachable bin tracks a test-owned table's "
      'length, not the production table',
      () {
        final table = [300.0, 200.0, 100.0];
        final finest = binForDistance(
          1,
          previousBin: null,
          boundariesMetres: table,
        );
        expect(finest, kMinZoomBin + table.length);
      },
    );
  });

  group('absorptionRadiusForBin', () {
    test(
      'bin 17 — hand-computed anchor: 72 * (1000/√2) / (1.5 * 874) ≈ 38.83 m',
      () {
        expect(absorptionRadiusForBin(17), closeTo(38.83423969903235, 1e-6));
      },
    );

    test(
      'bin 18 — hand-computed anchor: 72 * (500/√2) / (1.5 * 874) ≈ 19.42 m',
      () {
        expect(absorptionRadiusForBin(18), closeTo(19.417119849516176, 1e-6));
      },
    );

    test(
      'coarsest bin (13) — hand-computed anchor: '
      '72 * (8000*√2) / (1.5 * 874) ≈ 621.35 m',
      () {
        expect(
          absorptionRadiusForBin(kMinZoomBin),
          closeTo(621.3478351845177, 1e-6),
        );
      },
    );

    test('consecutive bins relate by kClusterBinRatio', () {
      expect(
        absorptionRadiusForBin(17),
        closeTo(absorptionRadiusForBin(18) * kClusterBinRatio, 1e-9),
      );
    });
  });

  group('cameraDistanceMetres', () {
    test('equator, zoom 15, 1000px viewport — hand-computed spot value', () {
      // metresPerPixel(15, 0) = 40075016.686 / (256 * 2^15) ≈ 4.777314
      // cameraDistanceMetres = 1.5 * 1000 * 4.777314 ≈ 7165.971
      expect(
        cameraDistanceMetres(zoom: 15, latDeg: 0, viewportHeightPx: 1000),
        closeTo(7165.971, 0.01),
      );
    });

    test(
      'lat 51.5, zoom 17, 874px viewport — matches the calibrated ~975 m HUD reading',
      () {
        expect(
          cameraDistanceMetres(zoom: 17, latDeg: 51.5, viewportHeightPx: 874),
          closeTo(974.711, 0.01),
        );
      },
    );
  });

  group('effectiveDistanceMetres', () {
    test(
      'at ratio 1.0, equals cameraDistanceMetres at the reference viewport height',
      () {
        for (final zoom in [kMinZoom, 17.0, kMaxZoom]) {
          expect(
            effectiveDistanceMetres(
              zoom: zoom,
              latDeg: 51.5,
              viewportRatio: 1.0,
            ),
            closeTo(
              cameraDistanceMetres(
                zoom: zoom,
                latDeg: 51.5,
                viewportHeightPx: kReferenceViewportHeightPx,
              ),
              1e-6,
            ),
          );
        }
      },
    );

    test('scales linearly with viewportRatio', () {
      final full = effectiveDistanceMetres(
        zoom: 17,
        latDeg: 51.5,
        viewportRatio: 1.0,
      );
      final half = effectiveDistanceMetres(
        zoom: 17,
        latDeg: 51.5,
        viewportRatio: 0.5,
      );
      expect(half, closeTo(full / 2, 1e-6));
    });
  });

  group('binForDistance', () {
    test(
      'a smaller viewport ratio yields a finer (higher) bin at the same zoom',
      () {
        const zoom = 17.0;
        const lat = 51.5;
        final full = effectiveDistanceMetres(
          zoom: zoom,
          latDeg: lat,
          viewportRatio: 1.0,
        );
        final half = effectiveDistanceMetres(
          zoom: zoom,
          latDeg: lat,
          viewportRatio: 0.5,
        );
        // A boundary just under the full-ratio distance, so ratio 1.0 stays
        // below it (bare bin) while the halved distance clears it.
        final table = [full - 1];

        final binFull = binForDistance(
          full,
          previousBin: null,
          boundariesMetres: table,
        );
        final binHalf = binForDistance(
          half,
          previousBin: null,
          boundariesMetres: table,
        );
        expect(binHalf, greaterThan(binFull));
      },
    );

    group('hysteresis (band and table test-pinned via the override)', () {
      const boundaries = [1000.0];
      const tolerance = 0.1; // ±10% of the 1000 m boundary => [900, 1100]
      final lowBin = kMinZoomBin;
      final highBin = kMinZoomBin + 1;

      test('wobbling inside the band keeps the bin — crossing up', () {
        // 950 is past the bare boundary (bare = highBin) but inside the
        // 900-1000 tolerance band, so the decisive threshold isn't cleared.
        expect(
          binForDistance(
            950,
            previousBin: lowBin,
            boundariesMetres: boundaries,
            hysteresisTolerance: tolerance,
          ),
          lowBin,
        );
      });

      test('a decisive crossing up flips the bin', () {
        expect(
          binForDistance(
            899,
            previousBin: lowBin,
            boundariesMetres: boundaries,
            hysteresisTolerance: tolerance,
          ),
          highBin,
        );
      });

      test('wobbling inside the band keeps the bin — crossing down', () {
        // 1050 is past the bare boundary (bare = lowBin) but inside the
        // 1000-1100 tolerance band.
        expect(
          binForDistance(
            1050,
            previousBin: highBin,
            boundariesMetres: boundaries,
            hysteresisTolerance: tolerance,
          ),
          highBin,
        );
      });

      test('a decisive crossing down flips the bin back', () {
        expect(
          binForDistance(
            1150,
            previousBin: highBin,
            boundariesMetres: boundaries,
            hysteresisTolerance: tolerance,
          ),
          lowBin,
        );
      });

      test('previousBin null applies no hysteresis — same inputs, no band', () {
        expect(
          binForDistance(
            950,
            previousBin: null,
            boundariesMetres: boundaries,
            hysteresisTolerance: tolerance,
          ),
          highBin,
        );
        expect(
          binForDistance(
            1050,
            previousBin: null,
            boundariesMetres: boundaries,
            hysteresisTolerance: tolerance,
          ),
          lowBin,
        );
      });
    });
  });
}
