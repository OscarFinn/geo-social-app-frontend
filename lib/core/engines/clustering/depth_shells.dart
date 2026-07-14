import 'dart:math';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

/// MapLibre GL-JS's camera-to-centre-distance factor (`tan(fov/2) = 1/3`).
/// Calibratable: native MapLibre's FOV may not match the JS renderer exactly,
/// so this is tuned against the on-device HUD readout rather than derived.
const double kCameraToCenterFactor = 1.5;

/// Camera position [cx], [cy], [cz] and forward unit vector [fx], [fy], [fz]
/// in the local projected metre frame (x = east, y = north, z = up), computed
/// once per recluster by [buildDepthPlan].
class CameraPose {
  const CameraPose({
    required this.cx,
    required this.cy,
    required this.cz,
    required this.fx,
    required this.fy,
    required this.fz,
  });

  final double cx;
  final double cy;
  final double cz;
  final double fx;
  final double fy;
  final double fz;

  /// Camera-space depth of ground point ([x], [y], z=0) — one dot product
  /// `(P - C) · f̂`. Two points at equal depth render at identical scale
  /// (the perspective divide scales by depth), regardless of Euclidean
  /// distance from the camera.
  double depthOf(double x, double y) =>
      (x - cx) * fx + (y - cy) * fy + (-cz) * fz;
}

/// Everything one recluster needs to turn a point's ground position into its
/// absorption radius: the camera [pose], the screen-bottom cull depth, and
/// [radiusPerDepth] — the slope of the continuous radius field.
///
/// A point at camera-plane depth `Z` clusters at radius `radiusPerDepth · Z`,
/// which works out to `kClusterPx` screen pixels everywhere on the view (the
/// perspective divide cancels the zoom), so clusters are tight near the camera
/// and wide far away with no bands or seams. At `pitchRad == 0` every ground
/// point sits at depth [d], so every radius is the same — identical to a plain
/// single-radius pass, by identity.
class DepthPlan {
  const DepthPlan({
    required this.pose,
    required this.cullDepth,
    required this.d,
    required this.radiusPerDepth,
  });

  final CameraPose pose;

  /// Points nearer than this (below the screen-bottom line / behind the camera)
  /// are dropped — they aren't visible and their radius would be degenerate.
  final double cullDepth;

  /// Camera-to-centre distance in metres (the HUD `dist` readout).
  final double d;

  /// Absorption radius per unit of plane depth: `R(Z) = radiusPerDepth · Z`.
  final double radiusPerDepth;

  /// Absorption radius in metres for a point at plane depth [z].
  double radiusForDepth(double z) => radiusPerDepth * (z * z);
}

/// Computes the pose constants and radius field for one recluster from the
/// camera's [zoom]/[pitchRad]/[bearingRad]/target, once per settle.
DepthPlan buildDepthPlan({
  required double zoom,
  required double pitchRad,
  required double bearingRad,
  required double targetX,
  required double targetY,
  required double viewportHeightPx,
  required double latDeg,
}) {
  final mpp = metresPerPixel(zoom, latDeg);
  final d = kCameraToCenterFactor * viewportHeightPx * mpp;

  final sinTheta = sin(pitchRad);
  final cosTheta = cos(pitchRad);
  final sinBeta = sin(bearingRad);
  final cosBeta = cos(bearingRad);

  final fx = sinTheta * sinBeta;
  final fy = sinTheta * cosBeta;
  final fz = -cosTheta;

  final cx = targetX - d * fx;
  final cy = targetY - d * fy;
  final cz = -d * fz; // = d * cosTheta (camera altitude)

  final pose = CameraPose(cx: cx, cy: cy, cz: cz, fx: fx, fy: fy, fz: fz);

  // Screen-bottom line: the ray at vertical FOV angle φ = atan(1/3) below the
  // view centre. cos/sin(θ−φ) expanded so no extra trig call is needed.
  final cosPhi = 3 / sqrt(10);
  final sinPhi = 1 / sqrt(10);
  final cosThetaMinusPhi = cosTheta * cosPhi + sinTheta * sinPhi;
  final cullDepth = d * cosTheta * cosPhi / cosThetaMinusPhi;

  // R(Z) = kClusterPx · Z / (kCameraToCenterFactor · H). At the target (Z=d)
  // this is kClusterPx · mpp — the old top-down radius — so flat is identity.
  final radiusPerDepth =
      kClusterPx / ((kCameraToCenterFactor * viewportHeightPx) * d);

  return DepthPlan(
    pose: pose,
    cullDepth: cullDepth,
    d: d,
    radiusPerDepth: radiusPerDepth,
  );
}
