/// Screen-space geometry and rasterisation for a cluster marker's ground-tie
/// connector — the stepped line from a floating card's edge down to its seed's
/// projected ground position. Recomputed every camera settle, since the two
/// points' screen separation changes with bearing, pitch and zoom.
///
/// [decomposeConnectorElbow] is pure geometry; the composers below only turn
/// shared pieces into PNG bytes. Nothing here touches MapLibre or Riverpod.
///
/// Every value governing the look — stroke, radii, pointer, attachment margin
/// and the strip library's lengths — comes from [MarkerStyle], alongside the
/// frame and text values the connector has to look like it belongs with.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show ScreenPoint;

import 'marker_style.dart';

// ── Pieces ───────────────────────────────────────────────────────────────

/// One drawable piece of a connector.
///
/// [corner] is a quarter arc reused at all four turn orientations via
/// `icon-rotate`, since they are 90° rotations of each other. The two runs are
/// the same strip image, one of them turned 90°.
enum ConnectorPart { verticalRun, horizontalRun, corner, trianglePointer }

/// A connector piece placed relative to one of the connector's two ends:
/// which [part] to draw, how long it is if it is a run, what radius it turns
/// on if it is a corner, how far to rotate its image, and where its centre
/// sits.
///
/// [centreOffset] is a true screen-pixel vector, y positive downward — from
/// the seed's own projected position for every piece except the pointer,
/// which is measured from the card's own anchor instead since it rides on
/// the card's coordinate rather than getting one of its own (see
/// [connectorFeatures]). For a run or corner, [connectorFeatures] turns the
/// offset into a ground coordinate of its own, so nothing downstream carries
/// a large `icon-offset`.
typedef ConnectorPiece = ({
  ConnectorPart part,
  double lengthPx,
  double cornerRadiusPx,
  double rotationDegrees,
  ui.Offset centreOffset,
  ui.Offset axis,
  bool excessTowardFarEnd,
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

/// [screenOffset] turned back by [rotationDegrees], ready for `icon-offset`.
///
/// The renderer offsets a symbol in the icon's own unrotated space and rotates
/// the result, so an offset that should read as a screen direction has to be
/// pre-turned by the inverse of the icon's own rotation. At rotation zero this is
/// the identity, which is why a bottom-edge pointer looks right and a side one
/// lands a quarter turn away — far enough to sit behind the card.
List<double> _offsetForRotation(
  ui.Offset screenOffset,
  double rotationDegrees,
) {
  final turned = _rotateQuarter(
    screenOffset,
    (4 - (rotationDegrees / 90).round()) % 4,
  );
  return [turned.dx, turned.dy];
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
  MarkerStyle style,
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
  MarkerStyle style,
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

    // A strip is drawn at its quantised length, so the excess has to go
    // somewhere. It goes to whichever end is hidden — into a corner arc, where
    // a solid strip in the same colour cannot be told from the arc it overlaps.
    // The two ends a viewer actually checks are the pointer, on the first run's
    // near end, and the ground dot, on the last run's far end.
    final isLast = i == vertices.length - 2;
    pieces.add((
      part: vertical ? ConnectorPart.verticalRun : ConnectorPart.horizontalRun,
      lengthPx: (end - start).distance,
      cornerRadiusPx: 0,
      rotationDegrees: vertical ? 0 : 90,
      centreOffset: (start + end) / 2 - ground,
      axis: direction,
      excessTowardFarEnd: !isLast,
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
        excessTowardFarEnd: false,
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
/// never landing within [MarkerStyle.connectorCornerMarginPx] of a card corner.
/// A ground point sitting diagonally beyond a corner therefore attaches to one
/// of the two adjacent edges and gets an ordinary turn, rather than being
/// pinned at the corner and clamped to somewhere the ground point is not.
///
/// The pointer is returned first and is the only card-anchored piece; see
/// [ConnectorAnchor].
List<ConnectorPiece> decomposeConnectorElbow({
  required ui.Offset groundScreen,
  required ui.Offset cardScreen,
  required ui.Size frameSize,
  double cardScale = 1.0,
  MarkerStyle style = kMarkerStyle,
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
      // The image points down at rest, so it takes the turn that carries down
      // onto this edge's outward direction — the inverse of the turn that
      // brought the edge into the solving frame.
      rotationDegrees: inverseTurns * 90.0,
      // A true screen-pixel vector from cardScreen to where the pointer
      // belongs, undivided: whether the renderer re-scales a symbol's stored
      // offset by its own depth ratio differs by platform (measured — see
      // [connectorFeatures]'s `emissionDivisor`), so cancelling that is its
      // job, not this geometry's.
      centreOffset:
          (attachment.at - cardScreen) +
          attachment.outward * style.connectorPointerProtrusionPx,
      axis: attachment.outward,
      excessTowardFarEnd: false,
    ),
    ..._piecesAlong(screenVertices, route.radius, groundScreen),
  ];
}

// ── Image library ────────────────────────────────────────────────────────

/// [lengthPx] rounded **up** onto [bucketsPx], so runs come from a small shared
/// set of registered strips rather than one composed per marker per settle.
///
/// Rounding up rather than to nearest is deliberate: the excess spills a pixel
/// or two into the corner arc or under the card, where a solid strip in the
/// same colour is invisible, whereas rounding down would leave a visible gap at
/// a turn.
double quantiseRunLength(double lengthPx, {required List<double> bucketsPx}) {
  for (final bucket in bucketsPx) {
    if (lengthPx <= bucket) return bucket;
  }
  return bucketsPx.last;
}

/// A run laid out as one or more strips, butted end to end.
///
/// Nothing bounds how long a connector can be, so a run longer than the longest
/// strip in the library is drawn from several. They are solid rectangles of one
/// colour, so the joins cannot be seen.
///
/// Segments are laid from whichever end has to land exactly — the pointer's on
/// the first run, the ground dot's on the last — so the final segment's rounding
/// excess falls off the end that is hidden inside a corner arc.
List<({double lengthPx, ui.Offset centreOffset})> _runSegments(
  ConnectorPiece piece,
  List<double> bucketsPx,
) {
  final longest = bucketsPx.last;
  final half = piece.axis * (piece.lengthPx / 2);
  final exactEnd = piece.excessTowardFarEnd
      ? piece.centreOffset - half
      : piece.centreOffset + half;
  final direction = piece.excessTowardFarEnd ? piece.axis : -piece.axis;

  final segments = <({double lengthPx, ui.Offset centreOffset})>[];
  var laid = 0.0;
  while (laid < piece.lengthPx) {
    final remaining = piece.lengthPx - laid;
    final drawn = remaining > longest
        ? longest
        : quantiseRunLength(remaining, bucketsPx: bucketsPx);
    segments.add((
      lengthPx: drawn,
      centreOffset: exactEnd + direction * (laid + drawn / 2),
    ));
    laid += drawn;
  }
  return segments;
}

/// Registration name for the corner arc of radius [radiusPx]. One image per
/// radius on the shape ladder, each reused at all four turn orientations.
String connectorCornerImageName(double radiusPx) =>
    'connector-corner-${radiusPx.round()}';

/// The triangular pointer image placed on the card edge.
const String kConnectorTriangleImage = 'connector-triangle';

/// Registration name for the strip of quantised length [lengthPx]. Runs of the
/// same bucket share one image, which is what keeps the library bounded.
String connectorRunImageName(double lengthPx) =>
    'connector-run-${lengthPx.round()}';

/// Every connector image to register at style load: one corner per radius, the
/// pointer, and one strip per bucket.
///
/// Bounded and registered once, rather than one bitmap per marker per settle.
/// Names come from the same functions the features ask by, so a strip
/// registered under a name nothing requests — which renders nothing, silently —
/// is not expressible.
List<String> connectorImageNames({MarkerStyle style = kMarkerStyle}) => [
  for (final radius in style.connectorCornerRadiiPx)
    connectorCornerImageName(radius),
  kConnectorTriangleImage,
  for (final length in style.connectorRunBucketsPx)
    connectorRunImageName(length),
];

/// The symbol features drawing one marker's connector.
///
/// Every piece is emitted at the ground coordinate under its own screen
/// position, via [unproject], and carries no `icon-offset` at all.
///
/// Offsets are what the renderer distorts. A symbol's anchor is projected
/// through the perspective, but a large offset from that anchor is not applied
/// in flat screen space under pitch — it is stretched in proportion to its own
/// length. Pieces sharing an anchor stretch together and stay coherent, so the
/// distortion only shows where two anchors meet, which is why the pointer used
/// to drift off the line it leaves. Giving each piece its own coordinate and a
/// zero offset removes the quantity being distorted rather than compensating for
/// it, and it costs nothing: these are rebuilt every settle regardless, and
/// unprojecting then reprojecting a screen position is the identity.
///
/// [sortKey] is the marker's screen depth and is identical across its pieces,
/// so they draw as a unit against other markers rather than interleaving;
/// [seedId] rides along because culling groups by marker, and two markers at
/// equal depth would share a sort key.
///
/// [emissionDivisor] is the one exception to "carries no icon-offset": the
/// pointer is the only piece with one, so it is the only one the renderer's
/// own re-scaling of that offset (which platforms disagree on — see the
/// pointer branch below) can distort. Callers state the divisor that cancels
/// their platform; the default of 1.0 assumes no such re-scaling happens.
List<Map<String, dynamic>> connectorFeatures({
  required String seedId,
  required ScreenPoint groundScreen,
  required ScreenPoint cardScreen,
  required double cardAnchorLat,
  required double cardAnchorLng,
  required ui.Size frameSize,
  required double sortKey,
  required ({double lat, double lng})? Function(double sx, double sy) unproject,
  required double Function(double sy) symbolPerspectiveScale,
  double emissionDivisor = 1.0,
  MarkerStyle style = kMarkerStyle,
}) {
  final pieces = decomposeConnectorElbow(
    groundScreen: ui.Offset(groundScreen.sx, groundScreen.sy),
    cardScreen: ui.Offset(cardScreen.sx, cardScreen.sy),
    frameSize: frameSize,
    // [cardScreen] is the real, ground-translate-applied foot, so the depth
    // the renderer reads through its own translated matrix is read straight
    // off its own row — no reconstructing the untranslated anchor first.
    cardScale: symbolPerspectiveScale(cardScreen.sy),
    style: style,
  );

  final buckets = style.connectorRunBucketsPx;
  final features = <Map<String, dynamic>>[];
  for (final piece in pieces) {
    final placements = switch (piece.part) {
      ConnectorPart.corner => [
        (
          image: connectorCornerImageName(piece.cornerRadiusPx),
          centreOffset: piece.centreOffset,
        ),
      ],
      ConnectorPart.trianglePointer => [
        (image: kConnectorTriangleImage, centreOffset: piece.centreOffset),
      ],
      ConnectorPart.verticalRun || ConnectorPart.horizontalRun => [
        for (final segment in _runSegments(piece, buckets))
          (
            image: connectorRunImageName(segment.lengthPx),
            centreOffset: segment.centreOffset,
          ),
      ],
    };

    for (final placement in placements) {
      // The pointer rides on the card's own coordinate, so the renderer
      // re-scales whatever is emitted here by its own depth ratio on iOS but
      // not on Android (measured — the two disagree). Dividing by
      // [emissionDivisor] before emission is what makes the stored
      // screen-pixel vector survive that round trip on either platform.
      if (piece.part == ConnectorPart.trianglePointer) {
        features.add({
          'type': 'Feature',
          'id': '$seedId-${features.length}',
          'geometry': {
            'type': 'Point',
            'coordinates': [cardAnchorLng, cardAnchorLat],
          },
          'properties': {
            'seedId': seedId,
            'piece': 'pointer',
            'iconImage': placement.image,
            // seam: the renderer applies icon-offset in the icon's own
            // unrotated space and rotates the result, so an offset meant to read
            // as a screen direction has to be turned back by the icon's own
            // rotation first. Only the pointer is affected — it is the one piece
            // that both rotates and carries an offset.
            'iconOffset': _offsetForRotation(
              placement.centreOffset / emissionDivisor,
              piece.rotationDegrees,
            ),
            'iconScale': 1.0,
            'iconRotate': piece.rotationDegrees,
            'sortKey': sortKey,
          },
        });
        continue;
      }

      final screenY = groundScreen.sy + placement.centreOffset.dy;
      final at = unproject(
        groundScreen.sx + placement.centreOffset.dx,
        screenY,
      );
      // Nothing on screen at every tilt the app permits sits past the horizon,
      // so this only guards against a pose that could not have been rendered.
      if (at == null) continue;

      features.add({
        'type': 'Feature',
        'id': '$seedId-${features.length}',
        'geometry': {
          'type': 'Point',
          'coordinates': [at.lng, at.lat],
        },
        'properties': {
          'seedId': seedId,
          'piece': 'run',
          'iconImage': placement.image,
          // Cancels the renderer's own perspective scaling, so a piece is drawn
          // at the size the geometry sized it and two pieces meant to meet are
          // not scaled apart by sitting at different depths.
          'iconScale': 1.0 / symbolPerspectiveScale(screenY),
          'iconRotate': piece.rotationDegrees,
          'sortKey': sortKey,
        },
      });
    }
  }
  return features;
}

// ── Rasterisation ────────────────────────────────────────────────────────

/// One straight run of a connector: a solid strip one stroke wide and
/// [lengthPx] long, drawn vertically.
///
/// The horizontal run is this same image turned 90° by `icon-rotate`, so one
/// library of strips indexed by length serves both orientations. Ends are
/// square rather than rounded so a run meets a corner arc with no seam and no
/// overlap; the ends that terminate instead of joining sit under the card or
/// the ground dot.
Future<Uint8List> composeConnectorRunImage({
  required double lengthPx,
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  final width = math.max(1, (style.connectorStrokeWidthPx * scale).ceil());
  final height = math.max(1, (lengthPx * scale).ceil());

  final recorder = ui.PictureRecorder();
  ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  ).drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = style.connectorColor,
  );

  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  return _encodePng(image);
}

/// The quarter arc of radius [radiusPx] joining two runs at a turn, on a square
/// canvas whose centre is the turn's own vertex.
///
/// Centring on the vertex is what lets one image cover all four turn
/// orientations: rotating a square about its centre by a multiple of 90° maps
/// the arc's quadrant onto each of the others, and the vertex — the only point
/// whose position a caller has to get right — never moves. The three empty
/// quadrants cost a few hundred transparent pixels against registering four
/// separate images.
///
/// The base orientation arrives from below the vertex and leaves to its right,
/// so the arc runs through the down-right quadrant between those two tangent
/// points.
Future<Uint8List> composeConnectorCornerImage({
  required double radiusPx,
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  final stroke = style.connectorStrokeWidthPx;
  final side = math.max(1, ((2 * radiusPx + stroke) * scale).ceil());

  final recorder = ui.PictureRecorder();
  final canvas =
      ui.Canvas(
          recorder,
          ui.Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
        )
        ..scale(scale)
        ..translate(radiusPx + stroke / 2, radiusPx + stroke / 2);

  // Curvature centre sits diagonally inside the turn, so the arc is tangent to
  // the vertical a radius below the vertex and to the horizontal a radius to
  // its right.
  canvas.drawArc(
    ui.Rect.fromCircle(center: ui.Offset(radiusPx, radiusPx), radius: radiusPx),
    math.pi,
    math.pi / 2,
    false,
    ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = style.connectorColor,
  );

  final picture = recorder.endRecording();
  final image = await picture.toImage(side, side);
  return _encodePng(image);
}

/// The triangular pointer marking which card edge a connector leaves from, on a
/// square canvas centred on the pointer's own middle so `icon-rotate` carries
/// it onto any edge.
///
/// Points down at rest, matching the bottom edge, which is where a card
/// floating above its ground point most often attaches.
Future<Uint8List> composeConnectorTriangleImage({
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  final widthPx = style.connectorPointerWidthPx;
  final heightPx = style.connectorPointerHeightPx;
  final side = math.max(1, (math.max(widthPx, heightPx) * scale * 2).ceil());
  final sidePx = side / scale;

  final recorder = ui.PictureRecorder();
  final canvas =
      ui.Canvas(
          recorder,
          ui.Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
        )
        ..scale(scale)
        ..translate(sidePx / 2, sidePx / 2);

  canvas.drawPath(
    ui.Path()
      ..moveTo(-widthPx / 2, -heightPx / 2)
      ..lineTo(widthPx / 2, -heightPx / 2)
      ..lineTo(0, heightPx / 2)
      ..close(),
    ui.Paint()..color = style.connectorColor,
  );

  final picture = recorder.endRecording();
  final image = await picture.toImage(side, side);
  return _encodePng(image);
}

/// Every connector image with its registration name, ready for `addImage`.
///
/// Named to match [connectorImageNames] by construction rather than by
/// convention: a strip registered under a name no feature asks for renders
/// nothing, and the failure is silent.
Future<List<({String name, Uint8List bytes, bool sdf})>>
composeConnectorImageSet({
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  final radii = style.connectorCornerRadiiPx;
  final lengths = style.connectorRunBucketsPx;

  // Composed concurrently: the library is a dozen or more images and this runs
  // at style load, ahead of any content rendering, so serialising the encodes
  // would push first paint out by their sum rather than their max.
  final composed = await Future.wait([
    for (final radius in radii)
      composeConnectorCornerImage(radiusPx: radius, style: style, scale: scale),
    composeConnectorTriangleImage(style: style, scale: scale),
    for (final length in lengths)
      composeConnectorRunImage(lengthPx: length, style: style, scale: scale),
  ]);

  return [
    for (var i = 0; i < radii.length; i++)
      (
        name: connectorCornerImageName(radii[i]),
        bytes: composed[i],
        sdf: false,
      ),
    (name: kConnectorTriangleImage, bytes: composed[radii.length], sdf: false),
    for (var i = 0; i < lengths.length; i++)
      (
        name: connectorRunImageName(lengths[i]),
        bytes: composed[radii.length + 1 + i],
        sdf: false,
      ),
  ];
}

Future<Uint8List> _encodePng(ui.Image image) async {
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}
