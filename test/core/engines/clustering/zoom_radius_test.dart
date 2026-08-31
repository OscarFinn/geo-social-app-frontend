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
      'a halving chain (ratio 2) between explicit max and min endpoints',
      () {
        expect(
          generateBinBoundaries(maxMetres: 8000, minMetres: 62.5, ratio: 2),
          [8000.0, 4000.0, 2000.0, 1000.0, 500.0, 250.0, 125.0, 62.5],
        );
      },
    );

    test('a different ratio and endpoints produce the right chain', () {
      // 810 / 3 / 3 / 3 / 3 = 10 — an exact chain, no floating-point drift.
      expect(generateBinBoundaries(maxMetres: 810, minMetres: 10, ratio: 3), [
        810.0,
        270.0,
        90.0,
        30.0,
        10.0,
      ]);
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
    });

    test("binForDistance's finest reachable bin tracks a test-owned table's "
        'length, not the production table', () {
      final table = [300.0, 200.0, 100.0];
      final finest = binForDistance(
        1,
        previousBin: null,
        boundariesMetres: table,
      );
      expect(finest, kMinZoomBin + table.length);
    });
  });

  group('absorptionRadiusForBin', () {
    // A test-owned table/ratio/pixels/factor/height throughout this group —
    // no production constant appears in an expected value, so a retune of
    // kClusterBinMaxMetres, kClusterPx, or any other production tunable can
    // never change what these anchors assert.
    const table = [1000.0, 500.0, 250.0];
    const ratio = 2.0;
    const pixels = 100.0;
    const cameraToCenterFactor = 2.0;
    const referenceViewportHeightPx = 500.0;

    test('middle bin (index 1) — hand-computed anchor: '
        '100 * (500/√2) / (2.0 * 500) ≈ 35.355 m', () {
      expect(
        absorptionRadiusForBin(
          kMinZoomBin + 2,
          boundariesMetres: table,
          ratio: ratio,
          pixels: pixels,
          cameraToCenterFactor: cameraToCenterFactor,
          referenceViewportHeightPx: referenceViewportHeightPx,
        ),
        closeTo(35.35533905932737, 1e-6),
      );
    });

    test('coarsest bin (kMinZoomBin) — hand-computed anchor: '
        '100 * (1000*√2) / (2.0 * 500) ≈ 141.421 m', () {
      expect(
        absorptionRadiusForBin(
          kMinZoomBin,
          boundariesMetres: table,
          ratio: ratio,
          pixels: pixels,
          cameraToCenterFactor: cameraToCenterFactor,
          referenceViewportHeightPx: referenceViewportHeightPx,
        ),
        closeTo(141.4213562373095, 1e-6),
      );
    });

    test('finest bin (last boundary) — hand-computed anchor: '
        '100 * (250/√2) / (2.0 * 500) ≈ 17.678 m', () {
      expect(
        absorptionRadiusForBin(
          kMinZoomBin + 3,
          boundariesMetres: table,
          ratio: ratio,
          pixels: pixels,
          cameraToCenterFactor: cameraToCenterFactor,
          referenceViewportHeightPx: referenceViewportHeightPx,
        ),
        closeTo(17.677669529663685, 1e-6),
      );
    });

    test('consecutive bins relate by ratio', () {
      expect(
        absorptionRadiusForBin(
          kMinZoomBin + 1,
          boundariesMetres: table,
          ratio: ratio,
        ),
        closeTo(
          absorptionRadiusForBin(
                kMinZoomBin + 2,
                boundariesMetres: table,
                ratio: ratio,
              ) *
              ratio,
          1e-9,
        ),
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

  group('subdivisionRadiusMetres', () {
    // The divisor and floor here are the test's own inputs, not production
    // tunables read back — the rule is what is under test, not the values.
    const divisor = 2.0;
    const floor = 5.0;

    test('divides the spread when that clears the floor', () {
      expect(
        subdivisionRadiusMetres(80, divisor: divisor, floorMetres: floor),
        80 / divisor,
      );
    });

    test('clamps to the floor when the divided spread undershoots it', () {
      final undershooting = floor * divisor / 2;
      expect(
        subdivisionRadiusMetres(
          undershooting,
          divisor: divisor,
          floorMetres: floor,
        ),
        floor,
      );
    });

    test('a zero spread still yields the floor', () {
      expect(
        subdivisionRadiusMetres(0, divisor: divisor, floorMetres: floor),
        floor,
      );
    });

    test('is monotonic in the spread above the floor', () {
      final small = subdivisionRadiusMetres(
        floor * divisor * 2,
        divisor: divisor,
        floorMetres: floor,
      );
      final large = subdivisionRadiusMetres(
        floor * divisor * 4,
        divisor: divisor,
        floorMetres: floor,
      );
      expect(large, greaterThan(small));
    });
  });
}
