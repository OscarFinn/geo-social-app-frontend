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

/// Earth circumference in metres — the same reference `core/utils/geo_utils.dart`
/// uses for its own ground-plane pixel conversions, kept independent here
/// rather than imported so this file stays free of `package:flutter/*`.
const double _kEarthCircumferenceMetres = 40075016.686;

/// Earth radius in metres, consistent with [_kEarthCircumferenceMetres].
const double _kEarthRadiusMetres = 6378137.0;

const double _kDegToRad = math.pi / 180.0;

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

  /// The ground coordinate under [sx]/[sy], or null past the horizon.
  ///
  /// The exact inverse of [project] rather than an approximation of it, so a
  /// position taken through both comes back where it started. That matters for
  /// anything that has to be drawn at a screen position it computed itself: a
  /// symbol anchored here and given no offset lands exactly on that position,
  /// with no large `icon-offset` for the renderer's perspective to distort.
  ({double lat, double lng})? unproject(double sx, double sy) {
    final u = sx - _originX;
    final v = sy - _originY;

    // Recovering the tilted y first is what makes this solvable: the
    // perspective divide depends on that component alone, so once it is known
    // the divide is a constant and x follows directly.
    final denominator = _cameraToCentre * math.cos(_tilt) + v * math.sin(_tilt);
    if (denominator.abs() < 1e-9) return null;
    final ty = v * _cameraToCentre / denominator;

    final depth = _cameraToCentre - ty * math.sin(_tilt);
    if (depth <= _cameraToCentre * 0.01) return null;
    final tx = u * depth / _cameraToCentre;

    final dx = tx * math.cos(_bearing) - ty * math.sin(_bearing);
    final dy = tx * math.sin(_bearing) + ty * math.cos(_bearing);

    final worldX = _centre.x + dx;
    final worldY = _centre.y + dy;

    final mercatorY = (180.0 - 360.0 * worldY / _worldSize) * math.pi / 180.0;
    return (
      lat: (math.atan(math.exp(mercatorY)) - math.pi / 4) * 360.0 / math.pi,
      lng: worldX / _worldSize * 360.0 - 180.0,
    );
  }

  /// The screen position of [lat]/[lng] once MapLibre's ground-applied
  /// `icon-translate-anchor: viewport` has been folded in (measured, connector
  /// probes 2026-07-26): the renderer treats a viewport translate as a ground
  /// displacement applied before projection, not a screen-space shift applied
  /// after it — which is why a translated icon foreshortens under tilt
  /// instead of reading at the commanded pixel count.
  ///
  /// [dxViewportPx]/[dyViewportPx] is the translate exactly as commanded (y
  /// down, matching `icon-translate`). It is turned from a viewport-relative
  /// direction into the world's fixed east/north axes by the camera's
  /// bearing, then converted to ground metres at the *camera target's* own
  /// Mercator scale — a fixed vector wherever on screen the anchor being
  /// translated sits — before being added to [lat]/[lng] and reprojected
  /// through [project].
  ///
  /// The metres-per-pixel factor is `cos(targetLat)`-scaled; using the
  /// anchor's own latitude instead, or dropping the factor altogether, misses
  /// by the same proportion the renderer's own ground-plane conversion would.
  ScreenPoint? groundTranslatedProject(
    double lat,
    double lng, {
    required double dxViewportPx,
    required double dyViewportPx,
  }) {
    final cosBearing = math.cos(_bearing);
    final sinBearing = math.sin(_bearing);
    final eastPx = dxViewportPx * cosBearing - dyViewportPx * sinBearing;
    final northPx = -dxViewportPx * sinBearing - dyViewportPx * cosBearing;

    final metresPerPixelAtCentre =
        _kEarthCircumferenceMetres * math.cos(targetLat * _kDegToRad) /
        _worldSize;
    final eastMetres = eastPx * metresPerPixelAtCentre;
    final northMetres = northPx * metresPerPixelAtCentre;

    final cosLat = math.cos(lat * _kDegToRad);
    final translatedLat =
        lat + northMetres / (_kDegToRad * _kEarthRadiusMetres);
    final translatedLng =
        lng + eastMetres / (_kDegToRad * _kEarthRadiusMetres * cosLat);

    return project(translatedLat, translatedLng);
  }

  /// The factor the renderer multiplies a point symbol's drawn size by at
  /// screen row [sy], from its own perspective ratio.
  ///
  /// Point symbols are not drawn at a constant screen size under pitch: the
  /// symbol shader scales them by `0.5 + 0.5 * (cameraToCentre / depth)`, so a
  /// symbol near the camera is drawn larger than one far away and only a symbol
  /// at the camera's centre point is drawn at exactly its own size. The scaling
  /// applies to any offset on the symbol as well as to its image.
  ///
  /// Anything whose drawn size *is* its geometry has to cancel this, or two
  /// pieces meant to meet are scaled by different amounts and no longer do.
  /// Feeding the reciprocal to a data-driven `icon-size` does that exactly.
  double symbolPerspectiveScale(double sy) {
    final v = sy - _originY;
    final denominator = _cameraToCentre * math.cos(_tilt) + v * math.sin(_tilt);
    if (denominator.abs() < 1e-9) return 1.0;
    final ty = v * _cameraToCentre / denominator;
    final depth = _cameraToCentre - ty * math.sin(_tilt);
    if (depth <= _cameraToCentre * 0.01) return 1.0;
    return (0.5 + 0.5 * _cameraToCentre / depth).clamp(0.5, 4.0);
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
