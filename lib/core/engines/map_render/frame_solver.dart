/// Engine-side owner of a marker's frame geometry: camera pose + marker →
/// the drawn frame's screen rect and depth scale, plus the connector
/// features solved from the same numbers. The runtime that sequences and
/// writes those features (`features/map/ui/map_screen/marker_group.dart`)
/// calls through here rather than solving the maths itself; the solved
/// values it depends on are pinned by
/// `test/features/map/ui/marker_group_geometry_characterisation_test.dart`.
///
/// Nothing here reads a controller or a Riverpod provider: every input is a
/// plain value, so the same solve later answers screen-priority-window
/// classification and tap disambiguation without either of them learning
/// about MapLibre.
library;

import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'camera_projection.dart';
import 'connector_geometry.dart';
import 'view_quad.dart' show ScreenPoint;

/// The screen rect a marker's card draws at, and the depth scale the
/// renderer applies to it — both anchored on [cardScreen], the ground-
/// translated foot every other card-relative computation (the connector's
/// attachment, the priority window's classification) is measured from.
typedef FrameGeometry = ({
  ScreenPoint cardScreen,
  ui.Rect rect,
  double depthScale,
});

/// One marker's ground seed, card centroid and drawn frame size — the plain
/// input [solveConnectorFeatures]/[solveCalibrationFeatures] project through
/// [projection] rather than reading a [MarkerCluster] or a `MarkerStyle`
/// directly, so a caller with either adapts at its own call site.
typedef ConnectorMarkerInput = ({
  String seedId,
  double groundLat,
  double groundLng,
  double centroidLat,
  double centroidLng,
  ui.Size frameSize,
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

/// Divisor the emitted pointer offset is divided by, so the renderer's own
/// re-scaling of a symbol's offset lands it back at the screen-pixel vector
/// the geometry solved for. iOS scales a symbol's stored offset by the same
/// ratio it scales its image ([depthScale], cancelling exactly); Android
/// draws the offset 1:1 at every depth regardless (measured, connector
/// probes — `marker-native-layers-handoff.md`, "Renderer behaviour").
double _connectorEmissionDivisor(double depthScale) =>
    Platform.isIOS ? depthScale : 1.0;

/// The connector features for every marker in [markers] under one settled
/// [projection] — the per-marker projection loop `MarkerGroup.publish` used
/// to run inline, now the one place both it and the future screen-priority
/// window ask for a marker's solved frame.
///
/// A marker whose ground, centroid or card foot doesn't solve to a screen
/// position (past the horizon) is skipped rather than drawn with a
/// meaningless coordinate — the same skip `publish` applied inline.
///
/// [onFrameSolved], if given, is called with every marker's [FrameGeometry]
/// as soon as it solves — the same per-marker frame this loop already
/// computes for the connector's own placement, handed back so a caller
/// needing it too (the screen priority window's classification) does not
/// solve it a second time.
List<Map<String, dynamic>> solveConnectorFeatures({
  required CameraProjection projection,
  required List<ConnectorMarkerInput> markers,
  required double cardFloatPx,
  required ConnectorGeometryStyle style,
  void Function(String seedId, FrameGeometry frame)? onFrameSolved,
}) {
  final features = <Map<String, dynamic>>[];
  for (final marker in markers) {
    final ground = projection.project(marker.groundLat, marker.groundLng);
    final centroid = projection.project(marker.centroidLat, marker.centroidLng);
    final frame = solveFrameGeometry(
      projection: projection,
      centroidLat: marker.centroidLat,
      centroidLng: marker.centroidLng,
      frameSize: marker.frameSize,
      cardFloatPx: cardFloatPx,
    );
    if (frame != null) onFrameSolved?.call(marker.seedId, frame);
    if (ground == null || centroid == null || frame == null) continue;

    features.addAll(
      connectorFeatures(
        seedId: marker.seedId,
        groundScreen: ground,
        // Each piece is emitted at the ground coordinate under its own screen
        // position, so none of them needs an icon-offset for the perspective
        // to distort. The pointer is emitted at this coordinate rather than
        // at its own, so its offset is scaled by whatever the card's is.
        cardAnchorLat: marker.centroidLat,
        cardAnchorLng: marker.centroidLng,
        unproject: projection.unproject,
        symbolPerspectiveScale: projection.symbolPerspectiveScale,
        cardScreen: frame.cardScreen,
        emissionDivisor: _connectorEmissionDivisor(frame.depthScale),
        // Screen depth, shared by every piece so one connector sorts as a
        // unit against other markers.
        sortKey: centroid.sy,
        frameSize: marker.frameSize,
        style: style,
      ),
    );
  }
  return features;
}

/// The real connectors, plus a short tick placed at the exact coordinate
/// each marker's believed frame corner sits at — a debug cross-check
/// against [solveConnectorFeatures]'s own placement, not itself part of the
/// solved connector geometry.
///
/// Deliberately a separate, simpler projection of each marker's frame
/// (`projection.project` on the centroid, not the ground-translated foot
/// [solveFrameGeometry] uses) — the two are meant to diverge if either the
/// translate or the frame size assumption is wrong, which is the whole
/// point of drawing both.
List<Map<String, dynamic>> solveCalibrationFeatures({
  required CameraProjection projection,
  required List<ConnectorMarkerInput> markers,
  required List<Map<String, dynamic>> connectors,
  required double cardFloatPx,
  required List<double> connectorRunBucketsPx,
}) {
  final ticks = <Map<String, dynamic>>[];

  void tick(double sx, double sy) {
    final at = projection.unproject(sx, sy);
    if (at == null) return;
    ticks.add({
      'type': 'Feature',
      'id': 'tick-${ticks.length}',
      'geometry': {
        'type': 'Point',
        'coordinates': [at.lng, at.lat],
      },
      'properties': {
        'seedId': 'calibration',
        'iconImage': connectorRunImageName(connectorRunBucketsPx.first),
        'iconScale': 1.0 / projection.symbolPerspectiveScale(sy),
        'iconRotate': 0,
        'sortKey': 1e9,
      },
    });
  }

  for (final marker in markers) {
    final centroid = projection.project(marker.centroidLat, marker.centroidLng);
    if (centroid == null) continue;

    final scale = projection.symbolPerspectiveScale(centroid.sy);
    final bottom = centroid.sy - cardFloatPx;
    final halfWidth = marker.frameSize.width * scale / 2;
    final top = bottom - marker.frameSize.height * scale;

    // The four corners of the rectangle the geometry believes the frame
    // occupies. They should land exactly on the frame's visible corners; any
    // daylight between them is the frame being a different size than assumed,
    // which is what would put the arrow off its edge.
    for (final x in [centroid.sx - halfWidth, centroid.sx + halfWidth]) {
      for (final y in [top, bottom]) {
        tick(x, y);
      }
    }
  }
  return [...connectors, ...ticks];
}
