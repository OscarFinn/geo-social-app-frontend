/// A marker connector's routed shape: reuses `connector_elbow.dart`'s
/// stepped-elbow solver (attachment-edge choice, corner-clearance/alignment
/// rules, the corner-radius ladder, ground-inside-card suppression) for the
/// routing *decisions*, then reassembles the solved pieces into plain
/// [Path]s this overlay strokes/fills directly -- no sprite library, no
/// run-length quantisation, no icon-rotate.
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart'
    show MarkerForm, PhotoMarker, TextMarker;
import 'package:geo_social/features/map/ui/marker/connector_elbow.dart';
import 'package:geo_social/features/map/ui/marker/marker_style.dart';

/// The static card frame [decomposeConnectorElbow] routes against for
/// [form] -- [MarkerStyle.photoSize] or [MarkerStyle.textSize], the same
/// dimensions the card itself is authored at, resolved or skeleton alike.
///
/// A [PhotoMarker] with no bytes yet actually renders at zero size (see
/// `marker_card.dart`), not [MarkerStyle.photoSize] -- routing against its
/// eventual resolved size anyway is deliberate, so the route settles into
/// its final shape immediately rather than jumping once the bytes land.
Size cardFrameSizeFor(MarkerForm form) => switch (form) {
  PhotoMarker() => kMarkerStyle.photoSize,
  TextMarker() => kMarkerStyle.textSize,
};

/// One marker's routed connector for one frame: the pieces
/// [decomposeConnectorElbow] chose between [cardScreen] (the card's
/// bottom-centre) and [groundScreen] (the seed dot), carried alongside the
/// two points themselves -- every [ConnectorPiece.centreOffset] needs one of
/// them to resolve to an absolute screen point (the pointer's is
/// [cardScreen]-relative, every run/corner's is [groundScreen]-relative).
typedef ConnectorRoute = ({
  List<ConnectorPiece> pieces,
  Offset cardScreen,
  Offset groundScreen,
});

/// Routes [form]'s connector between [cardScreen] and [groundScreen] by
/// calling [decomposeConnectorElbow] outright -- the routing decisions
/// (which edge, where the attachment lands, which corner radius survives)
/// are exactly the solver's, not reimplemented here. Null when the solver
/// found nothing to draw: [groundScreen] inside the card's own rect
/// suppresses the connector entirely, and a pose past the routing ladder's
/// reach (no candidate route survives trimming) declines the same way.
ConnectorRoute? connectorRouteFor(
  MarkerForm form,
  Offset cardScreen,
  Offset groundScreen,
) {
  final pieces = decomposeConnectorElbow(
    groundScreen: groundScreen,
    cardScreen: cardScreen,
    frameSize: cardFrameSizeFor(form),
  );
  if (pieces.isEmpty) return null;
  return (pieces: pieces, cardScreen: cardScreen, groundScreen: groundScreen);
}

/// [route]'s runs and corners as one continuous outline, meant to be
/// **stroked** at [MarkerStyle.connectorStrokeWidthPx] rather than filled --
/// a run's square-cut ends butt cleanly against the corner arc either side
/// of it, the same join the old strip/arc sprite pair drew, minus the seam.
///
/// Corner and run pieces carry no rotation of their own to decode: a run's
/// [ConnectorPiece.axis] is already its screen-space travel direction, and a
/// corner's two tangent directions are its neighbouring runs' axes -- always
/// present, since [decomposeConnectorElbow] never emits a corner without a
/// run on each side.
Path elbowPathFor(ConnectorRoute route) {
  final pieces = route.pieces;
  final path = Path();
  Offset? cursor;
  for (var i = 0; i < pieces.length; i++) {
    final piece = pieces[i];
    if (piece.part == ConnectorPart.trianglePointer) continue;

    if (piece.part == ConnectorPart.corner) {
      final vertex = route.groundScreen + piece.centreOffset;
      final dIn = pieces[i - 1].axis;
      final dOut = pieces[i + 1].axis;
      final r = piece.cornerRadiusPx;
      final start = vertex - dIn * r;
      final end = vertex + dOut * r;
      final centre = vertex + (dOut - dIn) * r;
      final startAngle = math.atan2(
        (start - centre).dy,
        (start - centre).dx,
      );
      final endAngle = math.atan2((end - centre).dy, (end - centre).dx);
      path.arcTo(
        Rect.fromCircle(center: centre, radius: r),
        startAngle,
        _shortestSweep(startAngle, endAngle),
        false,
      );
      cursor = end;
      continue;
    }

    final centre = route.groundScreen + piece.centreOffset;
    final half = piece.axis * (piece.lengthPx / 2);
    final start = centre - half;
    final end = centre + half;
    if (cursor == null) {
      path.moveTo(start.dx, start.dy);
    } else {
      path.lineTo(start.dx, start.dy);
    }
    path.lineTo(end.dx, end.dy);
    cursor = end;
  }
  return path;
}

/// The shortest signed turn from angle [from] to angle [to], in radians --
/// always exactly a quarter turn for the axis-aligned corners this file
/// draws. A raw `to - from` can land outside (-pi, pi] and sweep the long
/// way around; this picks the short one every time.
double _shortestSweep(double from, double to) {
  var diff = (to - from) % (2 * math.pi);
  if (diff > math.pi) diff -= 2 * math.pi;
  return diff;
}

/// [route]'s card-end pointer as a filled, closed triangle: apex
/// [MarkerStyle.connectorPointerHeightPx] out from the card edge along the
/// attachment's own outward direction (the same direction the elbow leaves
/// on), base [MarkerStyle.connectorPointerWidthPx] wide across it, standing
/// off the card by [MarkerStyle.connectorPointerProtrusionPx] (already
/// folded into [ConnectorPiece.centreOffset] by the solver).
///
/// A plain isoceles triangle inscribed in the same width/height box the old
/// sprite composed at -- its rasterised silhouette isn't reproduced pixel
/// for pixel, only its position, size and orientation.
Path pointerPathFor(ConnectorRoute route) {
  final pointer = route.pieces.first;
  final centre = route.cardScreen + pointer.centreOffset;
  final outward = pointer.axis;
  final side = Offset(-outward.dy, outward.dx);
  final halfHeight = kMarkerStyle.connectorPointerHeightPx / 2;
  final halfWidth = kMarkerStyle.connectorPointerWidthPx / 2;
  final apex = centre + outward * halfHeight;
  final baseCentre = centre - outward * halfHeight;
  final baseA = baseCentre + side * halfWidth;
  final baseB = baseCentre - side * halfWidth;
  return Path()
    ..moveTo(baseA.dx, baseA.dy)
    ..lineTo(baseB.dx, baseB.dy)
    ..lineTo(apex.dx, apex.dy)
    ..close();
}
