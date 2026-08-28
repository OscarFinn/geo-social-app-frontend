/// Engine-side owner of a marker's frame geometry: the fitted quad solver +
/// marker → the drawn frame's screen rect and depth scale. The
/// screen-priority-window classification
/// (`features/map/cluster_preview_selection_provider.dart`) calls through
/// here rather than solving the maths itself.
///
/// Nothing here reads a controller or a Riverpod provider: every input is a
/// plain value.
library;

import 'dart:ui' as ui;

import 'package:geo_social/core/engines/mercator.dart'
    show mercatorXFraction, mercatorYFraction;

import 'view_quad.dart' show GroundToScreen, ScreenPoint;

/// The screen rect a marker's card draws at, and the depth scale applied
/// to it — both anchored on [cardScreen], the ground-translated foot every
/// other card-relative computation is measured from.
typedef FrameGeometry = ({
  ScreenPoint cardScreen,
  ui.Rect rect,
  double depthScale,
});

/// [solveFrameGeometry]'s card-scale curve: a marker exactly at the
/// camera's own ground target draws at its natural size (depth ratio 1),
/// shrinking toward this floor as its ratio falls (never quite reaching it,
/// since a ratio only approaches zero at infinite distance) — an app-owned
/// design choice, not something the renderer dictates.
const double kMarkerDepthScaleFloor = 0.5;

/// Hard ceiling on how large the curve may grow a marker sitting far nearer
/// the camera than its own ground target.
const double kMarkerDepthScaleCeiling = 4.0;

/// The frame drawn at [centroidLat]/[centroidLng]: [solver]'s
/// ground-translated project of the card's floating foot ([cardFloatPx]
/// above the ground point, foreshortening under tilt like any ground
/// offset), scaled by its own depth relative to the camera's ground
/// target ([targetLat]/[targetLng]). Null past the horizon, where the
/// foot has no meaningful screen position.
FrameGeometry? solveFrameGeometry({
  required GroundToScreen solver,
  required double targetLat,
  required double targetLng,
  required double centroidLat,
  required double centroidLng,
  required ui.Size frameSize,
  required double cardFloatPx,
}) {
  final translated = solver.groundTranslatedProject(
    mercatorXFraction(centroidLng),
    mercatorYFraction(centroidLat),
    dxPx: 0,
    dyPx: -cardFloatPx,
  );
  if (translated == null) return null;

  final ratio = solver.depthRatio(
    targetMx: mercatorXFraction(targetLng),
    targetMy: mercatorYFraction(targetLat),
    mx: translated.ground.mx,
    my: translated.ground.my,
  );
  final depthScale = (kMarkerDepthScaleFloor + kMarkerDepthScaleFloor * ratio)
      .clamp(kMarkerDepthScaleFloor, kMarkerDepthScaleCeiling);
  final cardScreen = translated.screen;
  final drawnWidth = frameSize.width * depthScale;
  final drawnHeight = frameSize.height * depthScale;
  final rect = ui.Rect.fromLTWH(
    cardScreen.sx - drawnWidth / 2,
    cardScreen.sy - drawnHeight,
    drawnWidth,
    drawnHeight,
  );
  return (cardScreen: cardScreen, rect: rect, depthScale: depthScale);
}
