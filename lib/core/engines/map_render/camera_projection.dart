/// Ground-plane -> screen projection derived from a camera pose alone.
///
/// [GroundToScreen] in `view_quad.dart` fits the same mapping from four
/// corner unprojections, which costs a `toLatLng` round trip per corner and
/// so can only be refreshed at camera settle. This derives it from the pose
/// the map already pushes on every `onCameraMove`, in pure Dart with no
/// channel traffic, so screen positions stay correct mid-gesture.
///
/// Verified against the plugin's own `toScreenLocationBatch` on device: 0.3px
/// worst case on Android and 0.0px on iOS, including at 60° tilt. Note the
/// platform difference when comparing — Android answers in device pixels,
/// iOS in logical.
library;

import 'dart:math' as math;

import 'view_quad.dart' show ScreenPoint;

/// MapLibre's default vertical field of view, in radians. Places the camera
/// 1.5 viewport heights from the centre point (`0.5 / tan(fov / 2)`), which
/// is what makes the perspective divide below match the renderer's.
const double kCameraFovRadians = 0.6435011087932844;

/// Mercator latitude limit — beyond it the projection diverges.
const double _kMaxMercatorLat = 85.051129;

class CameraProjection {
  CameraProjection({
    required this.targetLat,
    required this.targetLng,
    required this.zoom,
    required this.bearingDegrees,
    required this.tiltDegrees,
    required this.viewportWidth,
    required this.viewportHeight,
    this.insetTop = 0,
    this.insetBottom = 0,
    this.insetLeft = 0,
    this.insetRight = 0,
  });

  final double targetLat;
  final double targetLng;
  final double zoom;
  final double bearingDegrees;
  final double tiltDegrees;
  final double viewportWidth;
  final double viewportHeight;

  /// Content insets, matching `updateContentInsets`: the camera centres on
  /// the middle of the inset-reduced area, not of the viewport.
  final double insetTop;
  final double insetBottom;
  final double insetLeft;
  final double insetRight;

  late final double _cameraToCentre =
      0.5 / math.tan(kCameraFovRadians / 2) * viewportHeight;
  late final double _bearing = bearingDegrees * math.pi / 180.0;
  late final double _tilt = tiltDegrees * math.pi / 180.0;
  late final double _worldSize = 512.0 * math.pow(2.0, zoom);
  late final ({double x, double y}) _centre = _world(targetLat, targetLng);

  double get _originX => viewportWidth / 2 + (insetLeft - insetRight) / 2;
  double get _originY => viewportHeight / 2 + (insetTop - insetBottom) / 2;

  ({double x, double y}) _world(double lat, double lng) {
    final clamped = lat.clamp(-_kMaxMercatorLat, _kMaxMercatorLat);
    return (
      x: (lng + 180.0) / 360.0 * _worldSize,
      y:
          (180.0 -
              (180.0 / math.pi) *
                  math.log(math.tan(math.pi / 4 + clamped * math.pi / 360.0))) /
          360.0 *
          _worldSize,
    );
  }

  /// Screen position of [lat]/[lng] in logical pixels, or null past the
  /// horizon — where camera depth crosses zero and every coordinate the
  /// perspective divide produces is meaningless rather than merely distant.
  ScreenPoint? project(double lat, double lng) {
    final point = _world(lat, lng);
    final dx = point.x - _centre.x;
    final dy = point.y - _centre.y;

    // Rotate the world under the camera, then tilt: a point further along
    // the view direction sits deeper, which is what shrinks it on screen.
    final sx = dx * math.cos(_bearing) + dy * math.sin(_bearing);
    final sy = -dx * math.sin(_bearing) + dy * math.cos(_bearing);

    final depth = _cameraToCentre - sy * math.sin(_tilt);
    if (depth <= _cameraToCentre * 0.01) return null;
    final k = _cameraToCentre / depth;

    return (sx: _originX + sx * k, sy: _originY + sy * math.cos(_tilt) * k);
  }

  /// Screen y the ground plane converges on as distance grows — the horizon.
  ///
  /// Falls out of the projection: as a point recedes, depth grows without
  /// bound and its screen offset tends to `-cameraToCentre / tan(tilt)`.
  /// Negative means the horizon is above the viewport, which is the case at
  /// every tilt the app permits, and is why screen corners always unproject
  /// onto the ground.
  double horizonScreenY({required double tilt}) {
    final radians = tilt * math.pi / 180.0;
    if (radians <= 0) return double.negativeInfinity;
    return _originY - _cameraToCentre / math.tan(radians);
  }

  /// Whether a marker anchored at [anchor] draws anywhere on screen.
  ///
  /// Markers are drawn offset from the point they are anchored to — a card
  /// floats above its ground position — so testing the anchor alone drops a
  /// marker whose card is fully visible just past an edge and keeps one
  /// whose card is entirely off the top. [width]/[height] are the drawn
  /// extent and [offsetY] its displacement from the anchor, negative upward.
  bool rectVisible(
    ScreenPoint anchor, {
    required double width,
    required double height,
    double offsetX = 0,
    double offsetY = 0,
  }) {
    final centreX = anchor.sx + offsetX;
    final centreY = anchor.sy + offsetY;
    return centreX + width / 2 >= 0 &&
        centreX - width / 2 <= viewportWidth &&
        centreY + height / 2 >= 0 &&
        centreY - height / 2 <= viewportHeight;
  }
}
