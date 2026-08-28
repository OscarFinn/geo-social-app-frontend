import 'dart:math';

import 'package:geo_social/core/engines/map_render/view_quad.dart';

/// A real pinhole camera over a flat ground plane, built from plain trig —
/// the independent ground truth [GroundToScreen]'s fitted mapping must
/// agree with, whatever field of view it's given. World axes: x east, y
/// north, z up. Bearing is clockwise from north (map convention); pitch 0
/// looks straight down. `unprojectScreen` is the test-side stand-in for
/// `controller.toLatLng`: it casts the ray through a screen point onto the
/// ground plane, which is how the production corner pairs come to exist.
class SyntheticCamera {
  SyntheticCamera({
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

  /// The camera-space depth at ground point [u]/[v] -- positive in front of
  /// the camera, growing with true distance along the view axis. The
  /// ground truth a fitted [GroundToScreen.depthRatio] must stay exactly
  /// proportional to.
  double depthAt(double u, double v) {
    final rel = (x: u - groundX, y: v - groundY, z: -height);
    return _dot(rel, _view);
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
