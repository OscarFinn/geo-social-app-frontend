/// Engine-side owner of a marker's frame geometry: camera pose + marker →
/// the drawn frame's screen rect and depth scale. The screen-priority-window
/// classification (`features/map/cluster_preview_selection_provider.dart`) calls
/// through here rather than solving the maths itself.
///
/// Nothing here reads a controller or a Riverpod provider: every input is a
/// plain value.
library;

import 'dart:ui' as ui;

import 'camera_projection.dart';
import 'view_quad.dart' show ScreenPoint;

/// The screen rect a marker's card draws at, and the depth scale the
/// renderer applies to it — both anchored on [cardScreen], the ground-
/// translated foot every other card-relative computation is measured from.
typedef FrameGeometry = ({
  ScreenPoint cardScreen,
  ui.Rect rect,
  double depthScale,
});

/// The frame drawn at [centroidLat]/[centroidLng]: [projection]'s
/// ground-translated project of the card's floating foot ([cardFloatPx]
/// above the ground point, foreshortened under tilt exactly as the
/// renderer's own translate is), scaled by its own depth. Null past the
/// horizon, where the foot has no meaningful screen position.
FrameGeometry? solveFrameGeometry({
  required CameraProjection projection,
  required double centroidLat,
  required double centroidLng,
  required ui.Size frameSize,
  required double cardFloatPx,
}) {
  final cardScreen = projection.groundTranslatedProject(
    centroidLat,
    centroidLng,
    dxViewportPx: 0,
    dyViewportPx: -cardFloatPx,
  );
  if (cardScreen == null) return null;

  final depthScale = projection.symbolPerspectiveScale(cardScreen.sy);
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
