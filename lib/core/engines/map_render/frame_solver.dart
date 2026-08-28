/// Engine-side owner of a marker's frame geometry: the fitted quad solver +
/// marker centroid → the drawn frame's screen rect. The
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

/// The screen rect a marker's card draws at, anchored on [cardScreen] — the
/// card's own bottom-centre foot, exactly where its connector attaches.
typedef FrameGeometry = ({ScreenPoint cardScreen, ui.Rect rect});

/// The frame drawn at [centroidLat]/[centroidLng]: [solver]'s plain ground
/// projection, lifted by [cardFloatPx] screen pixels — a flat offset, not a
/// foreshortened one — to the card's own foot, sized by [frameSize]. Null
/// past the horizon, where the point has no meaningful screen position.
FrameGeometry? solveFrameGeometry({
  required GroundToScreen solver,
  required double centroidLat,
  required double centroidLng,
  required ui.Size frameSize,
  required double cardFloatPx,
}) {
  final anchor = solver.project(
    mercatorXFraction(centroidLng),
    mercatorYFraction(centroidLat),
  );
  if (anchor == null) return null;

  final cardScreen = (sx: anchor.sx, sy: anchor.sy - cardFloatPx);
  final rect = ui.Rect.fromLTWH(
    cardScreen.sx - frameSize.width / 2,
    cardScreen.sy - frameSize.height,
    frameSize.width,
    frameSize.height,
  );
  return (cardScreen: cardScreen, rect: rect);
}
