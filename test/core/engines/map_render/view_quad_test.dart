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

  group('lodTileCover', () {
    test('pitch 0, maxDrop 0: exactly the full-zoom tiles under the view', () {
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
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final quad = _viewQuadOf(cam);
      final cover = lodTileCover(
        quad: quad,
        groundToScreen: fit,
        fullZoom: 16,
        maxDrop: 0,
        minZoom: 13,
        splitThresholdPx: 600,
      );

      // Flat and unrotated the quad IS its own bounding box, so the cover
      // must equal the plain bbox enumeration at full zoom.
      expect({
        for (final t in cover) (t.z, t.x, t.y),
      }, equals(_bboxTileKeys(quad, 16)));
      _expectExactCover(cover, _groundSamples(cam));
    });

    test('bearing 45 flat: exact cover, strictly cheaper than the bbox', () {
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
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final quad = _viewQuadOf(cam);
      final cover = lodTileCover(
        quad: quad,
        groundToScreen: fit,
        fullZoom: 16,
        maxDrop: 0,
        minZoom: 13,
        splitThresholdPx: 600,
      );

      expect(cover.length, lessThan(_bboxTileKeys(quad, 16).length));
      expect(cover.every((t) => t.z == 16), isTrue);
      _expectExactCover(cover, _groundSamples(cam));
    });

    test('pitch 60: mixed zooms, coarse tiles obey the cap, near field at '
        'full zoom', () {
      final cam = _SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 60,
        bearingDeg: 30,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final quad = _viewQuadOf(cam);
      final cover = lodTileCover(
        quad: quad,
        groundToScreen: fit,
        fullZoom: 16,
        maxDrop: 2,
        minZoom: 13,
        splitThresholdPx: 600,
      );

      final zooms = cover.map((t) => t.z).toSet();
      expect(
        zooms.length,
        greaterThanOrEqualTo(2),
        reason: 'strong perspective must engage the LoD',
      );
      expect(zooms.every((z) => z >= 14 && z <= 16), isTrue);

      for (final t in cover.where((t) => t.z < 16)) {
        expect(
          _measuredExtent(t, quad, fit),
          lessThanOrEqualTo(600 + 1e-6),
          reason: 'coarse tile ${t.z}/${t.x}/${t.y} exceeds the split cap',
        );
      }

      final near = cam.unprojectScreen(cam.screenW / 2, cam.screenH * 0.95);
      final hit = cover.where((t) => _tileContains(t, near)).toList();
      expect(hit, hasLength(1));
      expect(
        hit.single.z,
        16,
        reason: 'the near field must stay full-resolution',
      );

      _expectExactCover(cover, _groundSamples(cam));
    });

    test('every kept coarse tile honours the split threshold at its densest '
        'visible point', () {
      final cam = _SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 60,
        bearingDeg: 30,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final quad = _viewQuadOf(cam);
      // 2048 (and 1536) don't discriminate against this fixture: the
      // average measure's worst kept-tile ratio stays under 1 there, so
      // both measures agree and the test can't tell them apart. 1024 does,
      // with a clear margin (worst-vertex/threshold ratio ~1.34).
      const splitThresholdPx = 1024.0;
      final cover = lodTileCover(
        quad: quad,
        groundToScreen: fit,
        fullZoom: 16,
        maxDrop: 2,
        minZoom: 13,
        splitThresholdPx: splitThresholdPx,
      );

      for (final t in cover.where((t) => t.z < 16)) {
        final clipped = clipTileToQuad(t.z, t.x, t.y, quad);
        expect(clipped.length, greaterThanOrEqualTo(3));
        final tileSize = 1.0 / (1 << t.z);
        final worstDensity = clipped
            .map((p) => _maxAxisDensity(fit, p, tileSize))
            .reduce(max);
        expect(
          tileSize * worstDensity,
          lessThanOrEqualTo(splitThresholdPx * 1.001),
          reason:
              'coarse tile ${t.z}/${t.x}/${t.y} exceeds the split cap at its '
              'densest visible vertex',
        );
      }
    });

    test('minZoom floors the drop', () {
      final cam = _SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 60,
        bearingDeg: 30,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final fit = GroundToScreen.fromPairs(cam.cornerPairs())!;
      final quad = _viewQuadOf(cam);
      final cover = lodTileCover(
        quad: quad,
        groundToScreen: fit,
        fullZoom: 14,
        maxDrop: 3,
        minZoom: 13,
        splitThresholdPx: 600,
      );

      expect(cover.every((t) => t.z >= 13 && t.z <= 14), isTrue);
      _expectExactCover(cover, _groundSamples(cam));
    });
  });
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

bool _tileContains(LodTile t, GroundPoint p) {
  final n = (1 << t.z).toDouble();
  return p.mx >= t.x / n &&
      p.mx < (t.x + 1) / n &&
      p.my >= t.y / n &&
      p.my < (t.y + 1) / n;
}

void _expectExactCover(List<LodTile> cover, List<GroundPoint> samples) {
  for (final s in samples) {
    final hits = cover.where((t) => _tileContains(t, s)).length;
    expect(hits, 1, reason: 'ground (${s.mx}, ${s.my}) covered $hits times');
  }
}

/// The worse of [point]'s two per-axis local texel densities — screen
/// distance per unit ground step, by finite difference through [fit.project]
/// (mirrors the production split measure exactly: same eps, same per-axis
/// stepping) — scaled by [tileSize] this is screen px per full tile width at
/// that point.
double _maxAxisDensity(GroundToScreen fit, GroundPoint point, double tileSize) {
  final eps = tileSize * 1e-3;
  final base = fit.project(point.mx, point.my);
  final steppedX = fit.project(point.mx + eps, point.my);
  final steppedY = fit.project(point.mx, point.my + eps);
  final densityX =
      sqrt(
        (steppedX.sx - base.sx) * (steppedX.sx - base.sx) +
            (steppedX.sy - base.sy) * (steppedX.sy - base.sy),
      ) /
      eps;
  final densityY =
      sqrt(
        (steppedY.sx - base.sx) * (steppedY.sx - base.sx) +
            (steppedY.sy - base.sy) * (steppedY.sy - base.sy),
      ) /
      eps;
  return max(densityX, densityY);
}

/// Independent re-measure of a tile's visible screen extent, mirroring the
/// contract: clip to the quad, project the vertices, take the longest
/// dimension of their screen bounding box.
double _measuredExtent(LodTile t, List<GroundPoint> quad, GroundToScreen fit) {
  final clipped = clipTileToQuad(t.z, t.x, t.y, quad);
  expect(clipped.length, greaterThanOrEqualTo(3));
  var minX = double.infinity, maxX = double.negativeInfinity;
  var minY = double.infinity, maxY = double.negativeInfinity;
  for (final p in clipped) {
    final s = fit.project(p.mx, p.my);
    minX = min(minX, s.sx);
    maxX = max(maxX, s.sx);
    minY = min(minY, s.sy);
    maxY = max(maxY, s.sy);
  }
  return max(maxX - minX, maxY - minY);
}
