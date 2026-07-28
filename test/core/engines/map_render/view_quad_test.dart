import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';

/// A real pinhole camera over a flat ground plane, built from plain trig —
/// the independent ground truth the fitted mapping must agree with. World
/// axes: x east, y north, z up. Bearing is clockwise from north (map
/// convention); pitch 0 looks straight down. `unprojectScreen` is the
/// test-side stand-in for `controller.toLatLng`: it casts the ray through a
/// screen point onto the ground plane, which is how the production corner
/// pairs come to exist.
class _SyntheticCamera {
  _SyntheticCamera({
    required this.groundX,
    required this.groundY,
    required this.height,
    required double pitchDeg,
    required double bearingDeg,
    required double fovDeg,
    required this.screenW,
    required this.screenH,
  }) {
    final p = pitchDeg * pi / 180;
    final b = bearingDeg * pi / 180;
    _view = (x: sin(b) * sin(p), y: cos(b) * sin(p), z: -cos(p));
    _right = (x: cos(b), y: -sin(b), z: 0);
    _imageDown = _cross(_view, _right);
    _focal = (screenH / 2) / tan(fovDeg * pi / 180 / 2);
  }

  final double groundX;
  final double groundY;
  final double height;
  final double screenW;
  final double screenH;

  late final ({double x, double y, double z}) _view;
  late final ({double x, double y, double z}) _right;
  late final ({double x, double y, double z}) _imageDown;
  late final double _focal;

  ({double sx, double sy}) project(double u, double v) {
    final rel = (x: u - groundX, y: v - groundY, z: -height);
    final xCam = _dot(rel, _right);
    final yCam = _dot(rel, _imageDown);
    final zCam = _dot(rel, _view);
    return (
      sx: screenW / 2 + _focal * xCam / zCam,
      sy: screenH / 2 + _focal * yCam / zCam,
    );
  }

  ({double mx, double my}) unprojectScreen(double sx, double sy) {
    final a = (sx - screenW / 2) / _focal;
    final c = (sy - screenH / 2) / _focal;
    final dir = (
      x: _right.x * a + _imageDown.x * c + _view.x,
      y: _right.y * a + _imageDown.y * c + _view.y,
      z: _right.z * a + _imageDown.z * c + _view.z,
    );
    assert(dir.z < 0, 'screen point looks above the horizon');
    final t = height / -dir.z;
    return (mx: groundX + dir.x * t, my: groundY + dir.y * t);
  }

  /// The four screen corners unprojected to ground — the exact shape of the
  /// production input (toLatLng on each corner at settle).
  List<CornerPair> cornerPairs() => [
    for (final s in [
      (sx: 0.0, sy: 0.0),
      (sx: screenW, sy: 0.0),
      (sx: 0.0, sy: screenH),
      (sx: screenW, sy: screenH),
    ])
      (ground: unprojectScreen(s.sx, s.sy), screen: s),
  ];
}

double _dot(
  ({double x, double y, double z}) a,
  ({double x, double y, double z}) b,
) => a.x * b.x + a.y * b.y + a.z * b.z;

({double x, double y, double z}) _cross(
  ({double x, double y, double z}) a,
  ({double x, double y, double z}) b,
) => (
  x: a.y * b.z - a.z * b.y,
  y: a.z * b.x - a.x * b.z,
  z: a.x * b.y - a.y * b.x,
);

/// Fits the mapping from [cam]'s corner pairs and checks it reproduces the
/// camera's own projection on a 3x3 grid of interior screen points, each
/// unprojected to ground first so the comparison runs ground -> screen.
void _expectGridMatches(
  _SyntheticCamera cam,
  GroundToScreen fit,
  double tolPx,
) {
  for (var i = 1; i <= 3; i++) {
    for (var j = 1; j <= 3; j++) {
      final s = (sx: cam.screenW * i / 4, sy: cam.screenH * j / 4);
      final g = cam.unprojectScreen(s.sx, s.sy);
      final projected = fit.project(g.mx, g.my);
      expect(projected.sx, closeTo(s.sx, tolPx), reason: 'sx at grid ($i,$j)');
      expect(projected.sy, closeTo(s.sy, tolPx), reason: 'sy at grid ($i,$j)');
    }
  }
}

void main() {
  group('GroundToScreen.fromPairs', () {
    test('pitch 0: reproduces the camera everywhere, including beyond the '
        'corner rectangle (the affine degenerate case)', () {
      final cam = _SyntheticCamera(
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
        final projected = fit.project(g.mx, g.my);
        expect(projected.sx, closeTo(truth.sx, 1e-6));
        expect(projected.sy, closeTo(truth.sy, 1e-6));
      }
    });

    test('pitched and rotated: reproduces the camera across the view', () {
      final cam = _SyntheticCamera(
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
      final cam = _SyntheticCamera(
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
        final projected = fit.project(pair.ground.mx, pair.ground.my);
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
      final cam = _SyntheticCamera(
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
      final cam = _SyntheticCamera(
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
      final cam = _SyntheticCamera(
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

  group('tileCoverForQuad', () {
    test('pitch 0: exactly the full-zoom bbox tiles under the view', () {
      final cam = _SyntheticCamera(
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
      final cam = _SyntheticCamera(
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
}

/// A camera over central London at phone-portrait proportions — the pose
/// every quad test varies from, so a case names only what it changes.
_SyntheticCamera _camera({double pitchDeg = 0, double bearingDeg = 0}) =>
    _SyntheticCamera(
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
List<GroundPoint> _viewQuadOf(_SyntheticCamera cam) => [
  cam.unprojectScreen(0, 0),
  cam.unprojectScreen(cam.screenW, 0),
  cam.unprojectScreen(cam.screenW, cam.screenH),
  cam.unprojectScreen(0, cam.screenH),
];

/// A dense screen grid unprojected to ground: guaranteed-visible sample
/// points for the exactly-one-tile cover property.
List<GroundPoint> _groundSamples(_SyntheticCamera cam) => [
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
