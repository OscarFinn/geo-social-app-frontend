import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';

import '../../../support/synthetic_camera.dart';

/// Fits the mapping from [cam]'s corner pairs and checks it reproduces the
/// camera's own projection on a 3x3 grid of interior screen points, each
/// unprojected to ground first so the comparison runs ground -> screen.
void _expectGridMatches(SyntheticCamera cam, GroundToScreen fit, double tolPx) {
  for (var i = 1; i <= 3; i++) {
    for (var j = 1; j <= 3; j++) {
      final s = (sx: cam.screenW * i / 4, sy: cam.screenH * j / 4);
      final g = cam.unprojectScreen(s.sx, s.sy);
      final projected = fit.project(g.mx, g.my)!;
      expect(projected.sx, closeTo(s.sx, tolPx), reason: 'sx at grid ($i,$j)');
      expect(projected.sy, closeTo(s.sy, tolPx), reason: 'sy at grid ($i,$j)');
    }
  }
}

void main() {
  group('GroundToScreen.fromPairs', () {
    test('pitch 0: reproduces the camera everywhere, including beyond the '
        'corner rectangle (the affine degenerate case)', () {
      final cam = SyntheticCamera(
        groundX: 10,
        groundY: 20,
        height: 5,
        pitchDeg: 0,
        bearingDeg: 30,
        fovDeg: 50,
        screenW: 400,
        screenH: 800,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs());
      expect(fit, isNotNull);
      _expectGridMatches(cam, fit!, 1e-6);

      // Straight-down depth is constant, so the camera formula stays valid
      // arbitrarily far outside the view; an exact fit must extend with it.
      for (final g in [
        (mx: 10 + 40.0, my: 20 + 25.0),
        (mx: 10 - 33.0, my: 20 - 18.0),
      ]) {
        final truth = cam.project(g.mx, g.my);
        final projected = fit.project(g.mx, g.my)!;
        expect(projected.sx, closeTo(truth.sx, 1e-6));
        expect(projected.sy, closeTo(truth.sy, 1e-6));
      }
    });

    test('pitched and rotated: reproduces the camera across the view', () {
      final cam = SyntheticCamera(
        groundX: -3,
        groundY: 7,
        height: 4,
        pitchDeg: 45,
        bearingDeg: 30,
        fovDeg: 50,
        screenW: 400,
        screenH: 800,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs());
      expect(fit, isNotNull);
      _expectGridMatches(cam, fit!, 1e-6);
    });

    test('returns the given pairs back exactly', () {
      final cam = SyntheticCamera(
        groundX: 2,
        groundY: -1,
        height: 3,
        pitchDeg: 55,
        bearingDeg: 200,
        fovDeg: 50,
        screenW: 400,
        screenH: 800,
      );
      final pairs = cam.cornerPairs();
      final fit = GroundToScreen.fromPairs(pairs)!;
      for (final pair in pairs) {
        final projected = fit.project(pair.ground.mx, pair.ground.my)!;
        expect(projected.sx, closeTo(pair.screen.sx, 1e-6));
        expect(projected.sy, closeTo(pair.screen.sy, 1e-6));
      }
    });

    test('London-scale mercator fractions stay accurate '
        '(ill-conditioned raw system — normalisation required)', () {
      // Real magnitudes for a z16-ish settle over London: coordinates near
      // (0.4996, 0.3333) differing only in the 4th-5th decimal. Fitting on
      // the raw values loses most of the double-precision budget; the pass
      // criterion here is deliberately far tighter than that failure mode.
      final cam = SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 60,
        bearingDeg: 338,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs());
      expect(fit, isNotNull);
      _expectGridMatches(cam, fit!, 1e-4);
    });

    test('duplicate corner pair is degenerate: returns null', () {
      final cam = SyntheticCamera(
        groundX: 0,
        groundY: 0,
        height: 5,
        pitchDeg: 45,
        bearingDeg: 0,
        fovDeg: 50,
        screenW: 400,
        screenH: 800,
      );
      final pairs = cam.cornerPairs();
      final degenerate = [pairs[0], pairs[1], pairs[2], pairs[2]];
      expect(GroundToScreen.fromPairs(degenerate), isNull);
    });

    test('a pair count other than 4 is a caller bug: throws', () {
      final cam = SyntheticCamera(
        groundX: 0,
        groundY: 0,
        height: 5,
        pitchDeg: 45,
        bearingDeg: 0,
        fovDeg: 50,
        screenW: 400,
        screenH: 800,
      );
      final pairs = cam.cornerPairs();
      expect(
        () => GroundToScreen.fromPairs(pairs.sublist(0, 3)),
        throwsArgumentError,
      );
    });
  });

  group('GroundToScreen.fromViewQuad', () {
    test('matches fromPairs over the same corners', () {
      final cam = SyntheticCamera(
        groundX: 0.5,
        groundY: 0.33,
        height: 4e-5,
        pitchDeg: 50,
        bearingDeg: 210,
        fovDeg: 50,
        screenW: 400,
        screenH: 800,
      );
      final pairs = cam.cornerPairs();
      final fromPairs = GroundToScreen.fromPairs(pairs)!;
      final fromQuad = GroundToScreen.fromViewQuad(
        [for (final p in pairs) p.ground],
        width: cam.screenW,
        height: cam.screenH,
      )!;
      _expectGridMatches(cam, fromQuad, 1e-6);
      // Both constructors fit the identical 4 correspondences, so they must
      // agree on every query, not just the camera's own grid.
      for (final s in [(sx: 120.0, sy: 300.0), (sx: 280.0, sy: 600.0)]) {
        final g = cam.unprojectScreen(s.sx, s.sy);
        final a = fromPairs.project(g.mx, g.my);
        final b = fromQuad.project(g.mx, g.my);
        expect(b!.sx, closeTo(a!.sx, 1e-9));
        expect(b.sy, closeTo(a.sy, 1e-9));
      }
    });
  });

  group('GroundToScreen holds no camera constant', () {
    // The bug this whole solver replaces a formula for: an app-side FOV
    // figure that quietly diverged from the renderer's own. A fit that
    // recovers the camera exactly at every one of these -- deliberately
    // spanning a wide, arbitrary range, none of them the renderer's actual
    // 30 degrees -- proves the maths carries no such figure to go stale.
    for (final fovDeg in [18.0, 32.0, 50.0, 65.0, 80.0]) {
      test('exact recovery at fov $fovDeg° (pitched, rotated)', () {
        final cam = SyntheticCamera(
          groundX: 0.499644,
          groundY: 0.333320,
          height: 4e-5,
          pitchDeg: 35,
          bearingDeg: 205,
          fovDeg: fovDeg,
          screenW: 393,
          screenH: 852,
        );
        final fit = GroundToScreen.fromPairs(cam.cornerPairs());
        expect(fit, isNotNull, reason: 'fov $fovDeg');
        _expectGridMatches(cam, fit!, 1e-4);
      });
    }
  });

  group('GroundToScreen.unproject', () {
    for (final fovDeg in [24.0, 50.0, 70.0]) {
      for (final pitchDeg in [0.0, 25.0, 50.0]) {
        test(
          'is the exact inverse of project at fov $fovDeg pitch $pitchDeg',
          () {
            final cam = SyntheticCamera(
              groundX: 0.499644,
              groundY: 0.333320,
              height: 4e-5,
              pitchDeg: pitchDeg,
              bearingDeg: 40,
              fovDeg: fovDeg,
              screenW: 393,
              screenH: 852,
            );
            final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
            for (final s in [
              (sx: 196.5, sy: 426.0),
              (sx: 20.0, sy: 60.0),
              (sx: 370.0, sy: 800.0),
              (sx: 40.0, sy: 780.0),
              (sx: 350.0, sy: 90.0),
            ]) {
              final ground = fit.unproject(s.sx, s.sy);
              expect(ground, isNotNull, reason: 'no ground under $s');
              final back = fit.project(ground!.mx, ground.my);
              expect(back, isNotNull);
              expect(back!.sx, closeTo(s.sx, 1e-6), reason: 'x for $s');
              expect(back.sy, closeTo(s.sy, 1e-6), reason: 'y for $s');
            }
          },
        );
      }
    }
  });

  group('GroundToScreen.depthRatio', () {
    test('matches the synthetic camera\'s own true depth ratio', () {
      final cam = SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 58,
        bearingDeg: 12,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final target = cam.unprojectScreen(cam.screenW / 2, cam.screenH / 2);

      for (final s in [
        (sx: 196.5, sy: 700.0), // near field
        (sx: 100.0, sy: 200.0), // far field
        (sx: 300.0, sy: 500.0),
      ]) {
        final query = cam.unprojectScreen(s.sx, s.sy);
        final trueRatio =
            cam.depthAt(target.mx, target.my) / cam.depthAt(query.mx, query.my);
        final fittedRatio = fit.depthRatio(
          targetMx: target.mx,
          targetMy: target.my,
          mx: query.mx,
          my: query.my,
        );
        expect(fittedRatio, closeTo(trueRatio, 1e-6), reason: '$s');
      }
    });
  });

  group('GroundToScreen.groundTranslatedProject', () {
    test('zero offset is a no-op', () {
      final cam = SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 55,
        bearingDeg: 30,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final g = cam.unprojectScreen(150, 700);
      final plain = fit.project(g.mx, g.my)!;
      final translated = fit.groundTranslatedProject(
        g.mx,
        g.my,
        dxPx: 0,
        dyPx: 0,
      )!;
      expect(translated.ground.mx, closeTo(g.mx, 1e-12));
      expect(translated.ground.my, closeTo(g.my, 1e-12));
      expect(translated.screen.sx, closeTo(plain.sx, 1e-9));
      expect(translated.screen.sy, closeTo(plain.sy, 1e-9));
    });

    test('at pitch 0 the offset reads at exactly the commanded pixel count '
        '(no foreshortening to apply)', () {
      final cam = SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 0,
        bearingDeg: 0,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final g = cam.unprojectScreen(196.5, 426);
      final plain = fit.project(g.mx, g.my)!;
      final translated = fit.groundTranslatedProject(
        g.mx,
        g.my,
        dxPx: 12,
        dyPx: -32,
      )!;
      expect(translated.screen.sx, closeTo(plain.sx + 12, 1e-6));
      expect(translated.screen.sy, closeTo(plain.sy - 32, 1e-6));
    });

    test('the same upward offset foreshortens less in the far field than '
        'the near field under tilt', () {
      final cam = SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 58,
        bearingDeg: 0,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final near = cam.unprojectScreen(196.5, 750);
      final far = cam.unprojectScreen(196.5, 150);

      double liftPx(({double mx, double my}) g) {
        final plain = fit.project(g.mx, g.my)!;
        final lifted = fit.groundTranslatedProject(
          g.mx,
          g.my,
          dxPx: 0,
          dyPx: -32,
        )!;
        return plain.sy - lifted.screen.sy;
      }

      expect(liftPx(near), greaterThan(liftPx(far)));
    });

    test('past the horizon once translated: null rather than a wild point', () {
      // Steep tilt, anchor already close to the camera -- a big downward
      // (toward-camera) shift pushes the translated ground point behind the
      // camera even though the anchor itself is still in front of it.
      final cam = SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 60,
        bearingDeg: 0,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final g = cam.unprojectScreen(196.5, 845);
      expect(
        fit.groundTranslatedProject(g.mx, g.my, dxPx: 0, dyPx: 2000),
        isNull,
      );
    });
  });

  group('tileCoverForQuad', () {
    test('pitch 0: exactly the full-zoom bbox tiles under the view', () {
      final cam = SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 0,
        bearingDeg: 0,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final quad = _viewQuadOf(cam);
      final cover = tileCoverForQuad(quad: quad, zoom: 16);

      // Flat and unrotated the quad IS its own bounding box, so the cover
      // must equal the plain bbox enumeration.
      expect({
        for (final t in cover) (16, t.x, t.y),
      }, equals(_bboxTileKeys(quad, 16)));
      _expectExactCover(cover, _groundSamples(cam), zoom: 16);
    });

    test('bearing 45: exact cover, strictly cheaper than the bbox', () {
      final cam = SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 0,
        bearingDeg: 45,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final quad = _viewQuadOf(cam);
      final cover = tileCoverForQuad(quad: quad, zoom: 16);

      expect(cover.length, lessThan(_bboxTileKeys(quad, 16).length));
      _expectExactCover(cover, _groundSamples(cam), zoom: 16);
    });
  });

  group('quadFromCornerPairs', () {
    test('reorders the Z-ordered pairs into the perimeter cycle', () {
      final pairs = _camera(bearingDeg: 30, pitchDeg: 45).cornerPairs();

      expect(quadFromCornerPairs(pairs), [
        pairs[0].ground,
        pairs[1].ground,
        pairs[3].ground,
        pairs[2].ground,
      ]);
    });

    test('a pair count other than 4 is a caller bug: throws', () {
      final pairs = _camera().cornerPairs();

      expect(
        () => quadFromCornerPairs(pairs.sublist(0, 3)),
        throwsArgumentError,
      );
    });
  });

  group('quadBands', () {
    // quadFromCornerPairs order: TL, TR, BR, BL — screen top is the far edge
    // under pitch, screen bottom the near one.
    final quad = _viewQuadOf(_camera(pitchDeg: 55));
    final nearEdge = [quad[3], quad[2]];
    final farEdge = [quad[0], quad[1]];

    test('returns the requested count, each a four-corner ring', () {
      final bands = quadBands(quad, 10);

      expect(bands.length, 10);
      expect(bands.every((b) => b.length == 4), isTrue);
    });

    test('band 0 sits on the near edge and the last on the far edge', () {
      final bands = quadBands(quad, 10);

      // Winding is irrelevant to a fill, so the shared edge is compared as a
      // set — what matters is which edge of the quad each end band lands on.
      expect([bands.first[0], bands.first[1]], unorderedEquals(nearEdge));
      expect([bands.last[2], bands.last[3]], unorderedEquals(farEdge));
    });

    test('band 0 is the one nearest the camera', () {
      final cam = _camera(pitchDeg: 55);
      final bands = quadBands(_viewQuadOf(cam), 10);
      double distanceFromCamera(List<GroundPoint> band) {
        final mx = band.map((p) => p.mx).reduce((a, b) => a + b) / band.length;
        final my = band.map((p) => p.my).reduce((a, b) => a + b) / band.length;
        return sqrt(
          pow(mx - cam.groundX, 2).toDouble() +
              pow(my - cam.groundY, 2).toDouble(),
        );
      }

      expect(
        distanceFromCamera(bands.first),
        lessThan(distanceFromCamera(bands.last)),
      );
    });

    test('bands tile the quad — each one\'s far edge is the next one\'s '
        'near edge', () {
      final bands = quadBands(quad, 10);

      for (var k = 0; k < bands.length - 1; k++) {
        expect([bands[k][3], bands[k][2]], [bands[k + 1][0], bands[k + 1][1]]);
      }
    });

    test('successive bands step away from the near edge by an equal share of '
        'the quad', () {
      final bands = quadBands(quad, 10);
      final span = quad[0].my - quad[3].my;

      for (var k = 0; k < bands.length; k++) {
        expect(
          bands[k][0].my - quad[3].my,
          closeTo(span * k / 10, 1e-12),
          reason: 'band $k near edge',
        );
      }
    });

    test('a band count below one is a caller bug: throws', () {
      expect(() => quadBands(quad, 0), throwsArgumentError);
    });
  });

  group('pointInConvex', () {
    test('pitch 0: on-screen ground is inside, beyond the view is not', () {
      final cam = _camera();
      final quad = _viewQuadOf(cam);

      for (final g in _groundSamples(cam)) {
        expect(pointInConvex(g, quad), isTrue, reason: '(${g.mx}, ${g.my})');
      }
      expect(pointInConvex(_farOutside(quad), quad), isFalse);
    });

    test('pitched and rotated: on-screen ground is inside, beyond the view '
        'is not', () {
      final cam = _camera(pitchDeg: 55, bearingDeg: 200);
      final quad = _viewQuadOf(cam);

      for (final g in _groundSamples(cam)) {
        expect(pointInConvex(g, quad), isTrue, reason: '(${g.mx}, ${g.my})');
      }
      expect(pointInConvex(_farOutside(quad), quad), isFalse);
    });

    test('rejects a point inside the quad bounding box but outside the quad '
        'itself', () {
      // The whole reason the cull moves off a lat/lng box: under bearing the
      // box admits ground the camera cannot see, and its own corner is the
      // clearest example of it.
      final quad = _viewQuadOf(_camera(bearingDeg: 45));
      final boxCorner = (
        mx: quad.map((p) => p.mx).reduce(min),
        my: quad.map((p) => p.my).reduce(min),
      );

      expect(pointInConvex(boxCorner, quad), isFalse);
    });

    test('answers identically whichever way round the vertices run', () {
      final cam = _camera(pitchDeg: 55, bearingDeg: 200);
      final quad = _viewQuadOf(cam);
      final reversed = quad.reversed.toList();

      for (final g in [..._groundSamples(cam), _farOutside(quad)]) {
        expect(pointInConvex(g, reversed), pointInConvex(g, quad));
      }
    });

    test('is boundary inclusive at a vertex and along an edge', () {
      final quad = _viewQuadOf(_camera(pitchDeg: 55, bearingDeg: 200));
      final edgeMid = (
        mx: (quad[0].mx + quad[1].mx) / 2,
        my: (quad[0].my + quad[1].my) / 2,
      );

      expect(pointInConvex(quad[0], quad), isTrue);
      expect(pointInConvex(edgeMid, quad), isTrue);
    });
  });

  group('circleOverlapsConvex', () {
    // Plain 10x10 square — the same shape paddedCandidacyQuad's rectangle
    // case uses, so distances below are computed by hand rather than
    // re-deriving quad geometry here.
    final square = <GroundPoint>[
      (mx: 0.0, my: 0.0),
      (mx: 10.0, my: 0.0),
      (mx: 10.0, my: 10.0),
      (mx: 0.0, my: 10.0),
    ];

    test('a centre inside the quad overlaps at any radius, including zero', () {
      expect(circleOverlapsConvex((mx: 5.0, my: 5.0), 0.0, square), isTrue);
    });

    test('centre outside, facing an edge: overlaps once the radius reaches '
        'the edge, not before', () {
      // 3 units north of the top edge (my=0), directly above its midpoint —
      // the nearest point on the quad is (5, 0), distance exactly 3.
      const centre = (mx: 5.0, my: -3.0);

      expect(circleOverlapsConvex(centre, 2.9, square), isFalse);
      expect(circleOverlapsConvex(centre, 3.0, square), isTrue);
      expect(circleOverlapsConvex(centre, 3.1, square), isTrue);
    });

    test('centre outside, facing a corner: the nearest point is the corner '
        'itself, not a point on the infinite edge line', () {
      // (mx: -4, my: -3) is beyond both the left and top edges; the nearest
      // point on the square is the corner (0, 0), distance 5 (3-4-5
      // triangle) — a test against the infinite edge lines alone would
      // underestimate this as 3 (top) or 4 (left).
      const centre = (mx: -4.0, my: -3.0);

      expect(circleOverlapsConvex(centre, 4.9, square), isFalse);
      expect(circleOverlapsConvex(centre, 5.0, square), isTrue);
      expect(circleOverlapsConvex(centre, 5.1, square), isTrue);
    });

    test('answers identically whichever way round the vertices run', () {
      final reversed = square.reversed.toList();
      const centre = (mx: -4.0, my: -3.0);

      for (final r in [4.0, 5.0, 6.0]) {
        expect(
          circleOverlapsConvex(centre, r, reversed),
          circleOverlapsConvex(centre, r, square),
          reason: 'radius $r',
        );
      }
    });
  });

  group('paddedCandidacyQuad', () {
    // quadFromCornerPairs order: TL, TR, BR, BL, so quad[0]/quad[1] are the
    // far corners and quad[2]/quad[3] (BR, BL) are the near ones.
    final quad = _viewQuadOf(_camera(pitchDeg: 55, bearingDeg: 45));
    const maxTilt = 60.0;

    test('factor 1.0 is a no-op at tilt 0, mid-tilt, and max tilt', () {
      for (final tilt in [0.0, maxTilt / 2, maxTilt]) {
        final padded = paddedCandidacyQuad(
          quad,
          factor: 1.0,
          tiltDegrees: tilt,
          maxTiltDegrees: maxTilt,
        );

        for (var i = 0; i < 4; i++) {
          expect(padded[i], quad[i], reason: 'corner $i at tilt $tilt');
        }
      }
    });

    test('far corners are untouched at max tilt — bit-identical to the '
        'previous near-only construction', () {
      final padded = paddedCandidacyQuad(
        quad,
        factor: 2.0,
        tiltDegrees: maxTilt,
        maxTiltDegrees: maxTilt,
      );

      expect(padded[0], quad[0]);
      expect(padded[1], quad[1]);
    });

    test('tilt past maxTiltDegrees clamps: far corners still exactly '
        'pinned', () {
      final padded = paddedCandidacyQuad(
        quad,
        factor: 2.0,
        tiltDegrees: maxTilt + 30.0,
        maxTiltDegrees: maxTilt,
      );

      expect(padded[0], quad[0]);
      expect(padded[1], quad[1]);
    });

    test('exact corner positions for a known axis-aligned quad and factor — '
        'lateral and backward components both apply (near edge, tilt-'
        'independent)', () {
      // Plain rectangle: far edge at my=0, near edge at my=10. Perimeter
      // order matches quadFromCornerPairs: far-left, far-right, near-right,
      // near-left.
      final rectangle = <GroundPoint>[
        (mx: 0.0, my: 0.0),
        (mx: 10.0, my: 0.0),
        (mx: 10.0, my: 10.0),
        (mx: 0.0, my: 10.0),
      ];

      final padded = paddedCandidacyQuad(
        rectangle,
        factor: 2.0,
        tiltDegrees: 0.0,
        maxTiltDegrees: maxTilt,
      );

      // Lateral: near edge (length 10) scaled 2x about its midpoint (5, 10)
      // moves each corner 5 units sideways. Backward: the same distance (d =
      // (factor-1)/2 * L = 5) along the outward normal — here straight along
      // +my, since the near edge runs parallel to the mx axis and the far
      // edge sits at smaller my.
      expect(padded[2].mx, closeTo(15.0, 1e-9));
      expect(padded[2].my, closeTo(15.0, 1e-9));
      expect(padded[3].mx, closeTo(-5.0, 1e-9));
      expect(padded[3].my, closeTo(15.0, 1e-9));
    });

    test('rotated quad: the near edge midpoint shifts by exactly the pad '
        'distance, perpendicular to the near edge, away from the far edge — '
        'at every tilt, since the near edge never ramps down', () {
      const factor = 1.5;
      final nearLeft = quad[3];
      final nearRight = quad[2];
      final edge = (
        mx: nearRight.mx - nearLeft.mx,
        my: nearRight.my - nearLeft.my,
      );
      final edgeLength = sqrt(edge.mx * edge.mx + edge.my * edge.my);
      final d = (factor - 1) * edgeLength / 2;

      final farMid = (
        mx: (quad[0].mx + quad[1].mx) / 2,
        my: (quad[0].my + quad[1].my) / 2,
      );
      final nearMidBefore = (
        mx: (nearLeft.mx + nearRight.mx) / 2,
        my: (nearLeft.my + nearRight.my) / 2,
      );
      final depthDir = (
        mx: nearMidBefore.mx - farMid.mx,
        my: nearMidBefore.my - farMid.my,
      );

      for (final tilt in [0.0, maxTilt]) {
        final padded = paddedCandidacyQuad(
          quad,
          factor: factor,
          tiltDegrees: tilt,
          maxTiltDegrees: maxTilt,
        );
        final nearMidAfter = (
          mx: (padded[3].mx + padded[2].mx) / 2,
          my: (padded[3].my + padded[2].my) / 2,
        );
        // Scaling about the midpoint leaves the midpoint fixed, so any shift
        // in it is purely the backward translation — an independent read on
        // that term alone, without re-deriving the lateral scaling here too.
        final shift = (
          mx: nearMidAfter.mx - nearMidBefore.mx,
          my: nearMidAfter.my - nearMidBefore.my,
        );
        final shiftLength = sqrt(shift.mx * shift.mx + shift.my * shift.my);

        expect(shiftLength, closeTo(d, 1e-9), reason: 'tilt $tilt');
        expect(
          shift.mx * edge.mx + shift.my * edge.my,
          closeTo(0, 1e-9),
          reason: 'perpendicular to the near edge, tilt $tilt',
        );
        expect(
          shift.mx * depthDir.mx + shift.my * depthDir.my,
          greaterThan(0),
          reason: 'away from the far edge, never toward it, tilt $tilt',
        );
      }
    });

    test('tilt 0: the far edge widens laterally about its own midpoint, '
        'carrying the full factor, with zero outward-normal component — '
        'that push is near-edge-only', () {
      const factor = 1.5;
      final farLeft = quad[0];
      final farRight = quad[1];
      final farMidBefore = (
        mx: (farLeft.mx + farRight.mx) / 2,
        my: (farLeft.my + farRight.my) / 2,
      );

      final padded = paddedCandidacyQuad(
        quad,
        factor: factor,
        tiltDegrees: 0.0,
        maxTiltDegrees: maxTilt,
      );
      final farMidAfter = (
        mx: (padded[0].mx + padded[1].mx) / 2,
        my: (padded[0].my + padded[1].my) / 2,
      );

      // No translation term at all: the far midpoint itself must not move —
      // scaling about the midpoint leaves it fixed, so any drift here would
      // mean an outward push has leaked back in.
      expect(farMidAfter.mx, closeTo(farMidBefore.mx, 1e-9));
      expect(farMidAfter.my, closeTo(farMidBefore.my, 1e-9));

      // Each corner still carries the full lateral scaling, about that fixed
      // midpoint.
      expect(
        padded[0].mx - farMidAfter.mx,
        closeTo((farLeft.mx - farMidBefore.mx) * factor, 1e-9),
      );
      expect(
        padded[0].my - farMidAfter.my,
        closeTo((farLeft.my - farMidBefore.my) * factor, 1e-9),
      );
      expect(
        padded[1].mx - farMidAfter.mx,
        closeTo((farRight.mx - farMidBefore.mx) * factor, 1e-9),
      );
      expect(
        padded[1].my - farMidAfter.my,
        closeTo((farRight.my - farMidBefore.my) * factor, 1e-9),
      );
    });

    test('half tilt: the far edge\'s lateral spread is the exact linear '
        'midpoint between factor and 1.0, midpoint still fixed', () {
      const factor = 1.5;
      const halfTilt = maxTilt / 2;
      // farFactor at t=0.5 is exactly the midpoint of factor and 1.0 —
      // derive the expected far-edge corner spread from that midpoint factor
      // independently of the implementation's own interpolation.
      const farFactor = (factor + 1.0) / 2;
      final farLeft = quad[0];
      final farRight = quad[1];
      final farMidBefore = (
        mx: (farLeft.mx + farRight.mx) / 2,
        my: (farLeft.my + farRight.my) / 2,
      );

      final padded = paddedCandidacyQuad(
        quad,
        factor: factor,
        tiltDegrees: halfTilt,
        maxTiltDegrees: maxTilt,
      );
      final farMidAfter = (
        mx: (padded[0].mx + padded[1].mx) / 2,
        my: (padded[0].my + padded[1].my) / 2,
      );

      expect(farMidAfter.mx, closeTo(farMidBefore.mx, 1e-9));
      expect(farMidAfter.my, closeTo(farMidBefore.my, 1e-9));
      expect(
        padded[0].mx - farMidAfter.mx,
        closeTo((farLeft.mx - farMidBefore.mx) * farFactor, 1e-9),
      );
      expect(
        padded[0].my - farMidAfter.my,
        closeTo((farLeft.my - farMidBefore.my) * farFactor, 1e-9),
      );
    });

    test('admits ground just beyond the raw near edge, up to the padded '
        'extent, at max tilt', () {
      final padded = paddedCandidacyQuad(
        quad,
        factor: 1.5,
        tiltDegrees: maxTilt,
        maxTiltDegrees: maxTilt,
      );
      final mid = (
        mx: (quad[3].mx + quad[2].mx) / 2,
        my: (quad[3].my + quad[2].my) / 2,
      );
      // A point 1.25x out from the midpoint through a near corner: past the
      // raw quad's own edge (raw padding factor 1.0) but short of the full
      // 1.5x padded reach.
      GroundPoint beyond(GroundPoint corner) => (
        mx: mid.mx + (corner.mx - mid.mx) * 1.25,
        my: mid.my + (corner.my - mid.my) * 1.25,
      );

      for (final corner in [quad[2], quad[3]]) {
        final justBeyond = beyond(corner);
        expect(
          pointInConvex(justBeyond, quad),
          isFalse,
          reason: 'outside the raw quad',
        );
        expect(
          pointInConvex(justBeyond, padded),
          isTrue,
          reason: 'inside the padded quad',
        );
      }
    });

    test('ground well clear of the whole quad stays outside once padded, '
        'at max tilt', () {
      final padded = paddedCandidacyQuad(
        quad,
        factor: 1.5,
        tiltDegrees: maxTilt,
        maxTiltDegrees: maxTilt,
      );

      expect(pointInConvex(_farOutside(quad), padded), isFalse);
    });

    test('a corner count other than 4 is a caller bug: throws', () {
      expect(
        () => paddedCandidacyQuad(
          quad.sublist(0, 3),
          factor: 1.5,
          tiltDegrees: 0.0,
          maxTiltDegrees: maxTilt,
        ),
        throwsArgumentError,
      );
    });
  });
}

/// A camera over central London at phone-portrait proportions — the pose
/// every quad test varies from, so a case names only what it changes.
SyntheticCamera _camera({double pitchDeg = 0, double bearingDeg = 0}) =>
    SyntheticCamera(
      groundX: 0.499644,
      groundY: 0.333320,
      height: 4e-5,
      pitchDeg: pitchDeg,
      bearingDeg: bearingDeg,
      fovDeg: 50,
      screenW: 393,
      screenH: 852,
    );

/// A ground point a full quad-span clear of [quad]'s own bounding box, so it
/// is outside whatever shape the pose gave the quad.
GroundPoint _farOutside(List<GroundPoint> quad) {
  final maxMx = quad.map((p) => p.mx).reduce(max);
  final minMx = quad.map((p) => p.mx).reduce(min);
  final maxMy = quad.map((p) => p.my).reduce(max);
  return (mx: maxMx + (maxMx - minMx), my: maxMy);
}

/// The view quad as [lodTileCover] receives it: the four screen corners
/// unprojected to ground, in perimeter order.
List<GroundPoint> _viewQuadOf(SyntheticCamera cam) => [
  cam.unprojectScreen(0, 0),
  cam.unprojectScreen(cam.screenW, 0),
  cam.unprojectScreen(cam.screenW, cam.screenH),
  cam.unprojectScreen(0, cam.screenH),
];

/// A dense screen grid unprojected to ground: guaranteed-visible sample
/// points for the exactly-one-tile cover property.
List<GroundPoint> _groundSamples(SyntheticCamera cam) => [
  for (var i = 1; i < 10; i++)
    for (var j = 1; j < 20; j++)
      cam.unprojectScreen(cam.screenW * i / 10, cam.screenH * j / 20),
];

/// Every tile key at [zoom] in the quad's axis-aligned bounding box — the
/// pre-cull enumeration the true-quad cover is measured against.
Set<(int, int, int)> _bboxTileKeys(List<GroundPoint> quad, int zoom) {
  final tilesPerSide = (1 << zoom).toDouble();
  final westmost = quad.map((p) => p.mx).reduce(min);
  final eastmost = quad.map((p) => p.mx).reduce(max);
  final northmost = quad.map((p) => p.my).reduce(min);
  final southmost = quad.map((p) => p.my).reduce(max);

  final xMin = (westmost * tilesPerSide).floor();
  final xMax = (eastmost * tilesPerSide).floor();
  final yMin = (northmost * tilesPerSide).floor();
  final yMax = (southmost * tilesPerSide).floor();

  return {
    for (var x = xMin; x <= xMax; x++)
      for (var y = yMin; y <= yMax; y++) (zoom, x, y),
  };
}

bool _tileContains(({int x, int y}) t, int zoom, GroundPoint p) {
  final n = (1 << zoom).toDouble();
  return p.mx >= t.x / n &&
      p.mx < (t.x + 1) / n &&
      p.my >= t.y / n &&
      p.my < (t.y + 1) / n;
}

void _expectExactCover(
  List<({int x, int y})> cover,
  List<GroundPoint> samples, {
  required int zoom,
}) {
  for (final s in samples) {
    final hits = cover.where((t) => _tileContains(t, zoom, s)).length;
    expect(hits, 1, reason: 'ground (${s.mx}, ${s.my}) covered $hits times');
  }
}
