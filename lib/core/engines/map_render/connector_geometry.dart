/// Screen-space geometry for a cluster marker's ground-tie connector — the
/// stepped line from a floating card's edge down to its seed's projected
/// ground position. Recomputed every camera settle, since the two points'
/// screen separation changes with bearing, pitch and zoom.
///
/// [decomposeConnectorElbow] is pure routing geometry, reassembled into
/// stroked `Path`s by `features/map/ui/map_screen/marker_connector_path.dart`.
/// Engine-side because it is camera-pose-and-marker maths with no Flutter
/// dependency of its own — [ConnectorGeometryStyle] carries only the plain
/// numeric tunables the routing actually consumes, so a caller with a
/// richer, feature-side style object (colour, stroke —
/// `features/map/ui/marker/marker_style.dart`) adapts at the call site
/// rather than this file importing it.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

// ── Style ────────────────────────────────────────────────────────────────

/// The plain numeric tunables [decomposeConnectorElbow]/[connectorFeatures]
/// need, resolved ahead of time by the caller — never colour or stroke
/// width, which only the rasterisation (feature-side) reads.
class ConnectorGeometryStyle {
  const ConnectorGeometryStyle({
    required this.cornerRadiusPx,
    required this.connectorCornerClearancePx,
    required this.connectorAlignmentEpsilonPx,
    required this.connectorTightCornerRadiusPx,
    required this.connectorMinRunPx,
    required this.connectorCornerRadiusPx,
    required this.connectorPointerProtrusionPx,
  });

  /// The card frame's own corner radius — the room an attachment must clear
  /// scales with it.
  final double cornerRadiusPx;
  final double connectorCornerClearancePx;
  final double connectorAlignmentEpsilonPx;
  final double connectorTightCornerRadiusPx;
  final double connectorMinRunPx;
  final double connectorCornerRadiusPx;
  final double connectorPointerProtrusionPx;

  /// The turn radii the routing ladder tries, widest first.
  List<double> get connectorCornerRadiiPx => [
    connectorCornerRadiusPx,
    connectorTightCornerRadiusPx,
  ];
}

// ── Pieces ───────────────────────────────────────────────────────────────

/// One drawable piece of a connector.
///
/// [corner] is a quarter arc reused at all four turn orientations via
/// `icon-rotate`, since they are 90° rotations of each other. The two runs are
/// the same strip image, one of them turned 90°.
enum ConnectorPart { verticalRun, horizontalRun, corner, trianglePointer }

/// A connector piece placed relative to one of the connector's two ends:
/// which [part] it is, how long it is if it is a run, what radius it turns
/// on if it is a corner, which way it turns, and where its centre sits.
///
/// [centreOffset] is a true screen-pixel vector, y positive downward — from
/// the seed's own projected position for every piece except the pointer,
/// which is measured from the card's own anchor instead since it rides on
/// the card's coordinate rather than getting one of its own.
typedef ConnectorPiece = ({
  ConnectorPart part,
  double lengthPx,
  double cornerRadiusPx,
  double rotationDegrees,
  ui.Offset centreOffset,
  ui.Offset axis,
});

// ── Routing ──────────────────────────────────────────────────────────────

/// The four card edges a connector can attach to, in the order a tie between
/// equally-close attachments is settled.
///
/// Top and bottom win over the sides: a card floats above its ground point, so
/// the vertical edges are where a tie should land.
enum _Edge { bottom, top, left, right }

/// One candidate attachment: where on the card's outline the connector leaves,
/// which way it heads out, and how far the ground point is from it.
///
/// [quarterTurns] rotates screen space so this edge's outward direction becomes
/// +y. Solving every edge in that one frame is what keeps the routing below
/// free of per-edge arithmetic.
typedef _Attachment = ({
  ui.Offset at,
  ui.Offset outward,
  int quarterTurns,
  double distance,
});

/// [v] turned [turns] quarter-circles clockwise in screen space, y down.
///
/// Exact by construction rather than by trigonometry, so a value that should
/// land on an axis lands on it and the geometry stays free of float dust.
ui.Offset _rotateQuarter(ui.Offset v, int turns) => switch (turns % 4) {
  0 => v,
  1 => ui.Offset(-v.dy, v.dx),
  2 => ui.Offset(-v.dx, -v.dy),
  _ => ui.Offset(v.dy, -v.dx),
};

bool _sameDirection(ui.Offset a, ui.Offset b) =>
    (a.dx - b.dx).abs() < 1e-9 && (a.dy - b.dy).abs() < 1e-9;

/// `icon-rotate` for a turn whose legs leave its vertex along [a] and [b].
///
/// The base corner image arrives below its vertex and leaves to the right, so
/// its legs are down and right; each quarter turn carries both with it. Solving
/// by search over the four turns means the convention is stated once, here,
/// rather than encoded in a table of sign combinations.
double _cornerRotation(ui.Offset a, ui.Offset b) {
  for (var turns = 0; turns < 4; turns++) {
    final down = _rotateQuarter(const ui.Offset(0, 1), turns);
    final right = _rotateQuarter(const ui.Offset(1, 0), turns);
    if ((_sameDirection(down, a) && _sameDirection(right, b)) ||
        (_sameDirection(down, b) && _sameDirection(right, a))) {
      return turns * 90.0;
    }
  }
  return 0;
}

ui.Offset _unit(ui.Offset v) {
  final length = v.distance;
  return length == 0 ? ui.Offset.zero : v / length;
}

/// Where along [lo]..[hi] a connector attaches for a dot sitting at [target]
/// along that edge, given both ends of the span are reserved for the card's
/// rounded corners.
///
/// Holding the attachment clear of a corner forces an along-edge distance the
/// dot never asked for. Between [epsilon] — inside which the connector just runs
/// straight out — and [needed], the smallest turn that fits, that distance is
/// too far to run straight and too near to curve, and nothing can be drawn at
/// all. So the attachment slides further along the edge, away from the dot,
/// until a turn does fit.
///
/// Sliding away is what gains room: the shortage is along the edge, and moving
/// the attachment toward the edge's centre lengthens exactly that leg while
/// leaving the outward one untouched. It moves only as far as the turn requires,
/// and no further than the span allows — an edge with no room left to give is
/// starved on both axes at once, which the attachment cannot fix.
double _attachAlongEdge(
  double target,
  double lo,
  double hi, {
  required double epsilon,
  required double needed,
}) {
  if (lo > hi) return (lo + hi) / 2;
  final clamped = target.clamp(lo, hi);
  final forced = (target - clamped).abs();
  if (forced <= epsilon || forced >= needed) return clamped;
  final push = needed - forced;
  return target > clamped
      ? math.max(lo, clamped - push)
      : math.min(hi, clamped + push);
}

/// The closest legal attachment on [card]'s outline to [ground], or null when
/// the ground point is inside the card and needs no tie.
///
/// Candidates are scored by straight-line distance rather than by path length:
/// the orthogonal path to the two edges either side of a corner is *identically*
/// long whenever both clamps bite, so path length would tie on every diagonal
/// and leave the edge choice to the tie-break. Straight-line distance separates
/// them, putting a point far to one side on that side's edge and a point below
/// on the bottom.
_Attachment? _bestAttachment(
  ui.Rect card,
  ui.Offset ground,
  ConnectorGeometryStyle style,
  double cardScale,
) {
  // The card's own corner radius is drawn scaled along with the rest of it, so
  // the room reserved for clearing that corner has to scale too.
  final margin =
      style.cornerRadiusPx * cardScale + style.connectorCornerClearancePx;
  final epsilon = style.connectorAlignmentEpsilonPx;
  final needed = style.connectorTightCornerRadiusPx + style.connectorMinRunPx;
  _Attachment? best;

  for (final edge in _Edge.values) {
    final (ui.Offset at, ui.Offset outward, int turns) = switch (edge) {
      _Edge.bottom => (
        ui.Offset(
          _attachAlongEdge(
            ground.dx,
            card.left + margin,
            card.right - margin,
            epsilon: epsilon,
            needed: needed,
          ),
          card.bottom,
        ),
        const ui.Offset(0, 1),
        0,
      ),
      _Edge.top => (
        ui.Offset(
          _attachAlongEdge(
            ground.dx,
            card.left + margin,
            card.right - margin,
            epsilon: epsilon,
            needed: needed,
          ),
          card.top,
        ),
        const ui.Offset(0, -1),
        2,
      ),
      _Edge.left => (
        ui.Offset(
          card.left,
          _attachAlongEdge(
            ground.dy,
            card.top + margin,
            card.bottom - margin,
            epsilon: epsilon,
            needed: needed,
          ),
        ),
        const ui.Offset(-1, 0),
        3,
      ),
      _Edge.right => (
        ui.Offset(
          card.right,
          _attachAlongEdge(
            ground.dy,
            card.top + margin,
            card.bottom - margin,
            epsilon: epsilon,
            needed: needed,
          ),
        ),
        const ui.Offset(1, 0),
        1,
      ),
    };

    // Only an edge the ground point lies beyond can be left outward; the
    // others would need the connector to double back across the card.
    if ((ground - at).dx * outward.dx + (ground - at).dy * outward.dy <= 0) {
      continue;
    }

    final distance = (ground - at).distance;
    // Strictly less, so an earlier edge in _Edge.values keeps a tie.
    if (best == null || distance < best.distance) {
      best = (
        at: at,
        outward: outward,
        quarterTurns: turns,
        distance: distance,
      );
    }
  }
  return best;
}

/// The axis-aligned path from an attachment at the origin out to [g], in the
/// frame where the attachment's outward direction is +y — or null when [g] is
/// too close for any shape on the ladder to reach it legibly.
///
/// Rungs are tried most-elaborate first, so the stepped elbow — the design's
/// normal look — is taken whenever there is room for it, and the near field
/// degrades to a single turn and then to a tighter one. Nothing squares a turn
/// off: a mitred corner reads as inconsistent against every other corner on
/// screen, so the radius shrinks instead.
({List<ui.Offset> vertices, double radius})? _route(
  ui.Offset g,
  ConnectorGeometryStyle style,
) {
  if (g.dx.abs() <= style.connectorAlignmentEpsilonPx) {
    return (vertices: [ui.Offset.zero, ui.Offset(0, g.dy)], radius: 0);
  }

  final minRun = style.connectorMinRunPx;
  final mid = g.dy / 2;
  // The step is offered at the full radius only. Tightening a turn is what
  // buys reach in the near field, and a near-field case has room for one turn
  // long before it has room for two — so a tight radius always goes to the
  // single-turn shape rather than keeping the step alive a rung longer.
  final candidates = <({List<ui.Offset> vertices, List<double> radii})>[
    (
      vertices: [ui.Offset.zero, ui.Offset(0, mid), ui.Offset(g.dx, mid), g],
      radii: [style.connectorCornerRadiusPx],
    ),
    (
      vertices: [ui.Offset.zero, ui.Offset(0, g.dy), g],
      radii: style.connectorCornerRadiiPx,
    ),
  ];

  for (final candidate in candidates) {
    for (final radius in candidate.radii) {
      if (_survivesTrimming(candidate.vertices, radius, minRun)) {
        return (vertices: candidate.vertices, radius: radius);
      }
    }
  }
  return null;
}

/// Whether every segment of [vertices] still reads as a segment once each of
/// its turning ends gives up [radius] to the arc.
bool _survivesTrimming(List<ui.Offset> vertices, double radius, double minRun) {
  for (var i = 0; i < vertices.length - 1; i++) {
    final span = (vertices[i + 1] - vertices[i]).distance;
    final trims =
        (i == 0 ? 0 : radius) + (i == vertices.length - 2 ? 0 : radius);
    if (span - trims < minRun) return false;
  }
  return true;
}

/// Splits an axis-aligned screen-space [vertices] path into runs and corners.
///
/// Every run's extent is derived from its own two neighbouring vertices, so a
/// run that begins at a turn cannot be placed as though it began at the path's
/// end — the two are the same expression here rather than eight hand-written
/// ones. Corners sit on their vertex, which is what the corner image is
/// centred on.
List<ConnectorPiece> _piecesAlong(
  List<ui.Offset> vertices,
  double radius,
  ui.Offset ground,
) {
  final pieces = <ConnectorPiece>[];
  for (var i = 0; i < vertices.length - 1; i++) {
    final from = vertices[i];
    final to = vertices[i + 1];
    final direction = _unit(to - from);
    final start = from + direction * (i == 0 ? 0 : radius);
    final end = to - direction * (i == vertices.length - 2 ? 0 : radius);
    final vertical = direction.dx.abs() < 1e-9;
    final isLast = i == vertices.length - 2;
    pieces.add((
      part: vertical ? ConnectorPart.verticalRun : ConnectorPart.horizontalRun,
      lengthPx: (end - start).distance,
      cornerRadiusPx: 0,
      rotationDegrees: vertical ? 0 : 90,
      centreOffset: (start + end) / 2 - ground,
      axis: direction,
    ));

    if (!isLast) {
      pieces.add((
        part: ConnectorPart.corner,
        lengthPx: 0,
        cornerRadiusPx: radius,
        rotationDegrees: _cornerRotation(
          -direction,
          _unit(vertices[i + 2] - to),
        ),
        centreOffset: to - ground,
        axis: ui.Offset.zero,
      ));
    }
  }
  return pieces;
}

/// Splits the connector between [cardScreen] — the card's bottom-centre, where
/// an `icon-anchor: bottom` symbol pins its foot — and [groundScreen] into the
/// pieces that draw it, or an empty list when there is nothing worth drawing.
///
/// Drawing a connector as one rasterised image wastes almost all of it: the
/// bitmap is sized to the elbow's bounding box while the strokes occupy a
/// percent or two of that area, and every transparent pixel is resident for the
/// session because registered images are never freed. Split into strips the
/// same connector costs a fortieth of the pixels, and the corners become shared
/// images rather than part of every marker's own bitmap.
///
/// The attachment slides along whichever edge is closest to the ground point,
/// never landing within the card's own corner clearance of a card corner. A
/// ground point sitting diagonally beyond a corner therefore attaches to one
/// of the two adjacent edges and gets an ordinary turn, rather than being
/// pinned at the corner and clamped to somewhere the ground point is not.
///
/// The pointer is returned first and is the only card-anchored piece; see
/// [ConnectorAnchor].
List<ConnectorPiece> decomposeConnectorElbow({
  required ui.Offset groundScreen,
  required ui.Offset cardScreen,
  required ui.Size frameSize,
  required ConnectorGeometryStyle style,
  double cardScale = 1.0,
}) {
  // [frameSize] is the size the card was composed at; the renderer draws it
  // scaled by its own depth, so the edge the connector attaches to is not where
  // the composed size says it is. Bottom-anchored, so the foot stays put and the
  // card grows upward and outward from it.
  final drawnWidth = frameSize.width * cardScale;
  final drawnHeight = frameSize.height * cardScale;
  final card = ui.Rect.fromLTWH(
    cardScreen.dx - drawnWidth / 2,
    cardScreen.dy - drawnHeight,
    drawnWidth,
    drawnHeight,
  );
  if (card.contains(groundScreen)) return const [];

  final attachment = _bestAttachment(card, groundScreen, style, cardScale);
  if (attachment == null) return const [];

  final route = _route(
    _rotateQuarter(groundScreen - attachment.at, attachment.quarterTurns),
    style,
  );
  if (route == null) return const [];

  final inverseTurns = (4 - attachment.quarterTurns) % 4;
  final screenVertices = [
    for (final vertex in route.vertices)
      attachment.at + _rotateQuarter(vertex, inverseTurns),
  ];

  return [
    (
      part: ConnectorPart.trianglePointer,
      lengthPx: 0,
      cornerRadiusPx: 0,
      // The pointer points down at rest, so it takes the turn that carries
      // down onto this edge's outward direction — the inverse of the turn
      // that brought the edge into the solving frame.
      rotationDegrees: inverseTurns * 90.0,
      // A true screen-pixel vector from cardScreen to where the pointer
      // belongs.
      centreOffset:
          (attachment.at - cardScreen) +
          attachment.outward * style.connectorPointerProtrusionPx,
      axis: attachment.outward,
    ),
    ..._piecesAlong(screenVertices, route.radius, groundScreen),
  ];
}
