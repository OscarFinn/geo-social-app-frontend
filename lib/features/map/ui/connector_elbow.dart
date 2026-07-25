/// Screen-space geometry and rasterisation for a cluster marker's ground-tie
/// connector — the stepped line from a ground marker's projected screen
/// position to its floating card's. Recomputed fresh every camera settle,
/// since the two points' separation changes with bearing, pitch and zoom. See
/// `docs/marker-native-layers-plan.md`'s "Ground tie" section.
///
/// [computeConnectorElbowGeometry] is pure; [composeConnectorElbowImage] only
/// turns that geometry into PNG bytes. Registering the result as a symbol
/// image and driving it from a live camera is a later lot's job — nothing
/// here touches MapLibre or Riverpod.
///
/// Stroke width, corner radius and colour come from [MarkerStyle], alongside
/// the frame and text values the connector has to look like it belongs with.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show ScreenPoint;

import 'marker_style.dart';

// ── Geometry ─────────────────────────────────────────────────────────────

/// [vertices] are the stepped path's corners in draw order — either the two
/// endpoints directly ([degenerate]: true) or four points (ground marker,
/// the horizontal step's two corners, card) for a caller to stroke with
/// rounded joins.
///
/// [bounds] is the stroked path's own bounding box — the vertices' extent
/// inflated by half the stroke width — which is also the rasterised image's
/// size; see [composeConnectorElbowImage].
///
/// [iconOffset] is the pixel vector a symbol layer configured with
/// `icon-anchor: 'center'` must apply so the point in the rasterised image
/// standing for the ground marker lands back on the feature's own projected
/// screen position instead of the image's centre. A different anchor needs
/// its offset recomputed against that anchor's own reference point.
typedef ConnectorElbowGeometry = ({
  List<ui.Offset> vertices,
  bool degenerate,
  ui.Rect bounds,
  ui.Offset iconOffset,
});

/// Computes the stepped-elbow path connecting [groundScreen] (the ground
/// marker's projected screen position) to [cardScreen] (the card's), plus
/// the bounding box and icon-offset a caller needs to place the rasterised
/// result. See [ConnectorElbowGeometry].
///
/// The step sits at the arithmetic midpoint of the two points' y, so a
/// ground marker that projects above its card — pitch can put a seed
/// further from the camera than its centroid above it on screen — produces
/// the exact mirror image of the ordinary case with no branch of its own.
///
/// When the endpoints are within [alignmentEpsilonPx] of the same x, the
/// path degenerates to a plain vertical: [cardScreen]'s x is snapped to
/// [groundScreen]'s so the line is truly vertical, and no step is drawn.
ConnectorElbowGeometry computeConnectorElbowGeometry({
  required ui.Offset groundScreen,
  required ui.Offset cardScreen,
  MarkerStyle style = kMarkerStyle,
}) {
  final strokeWidthPx = style.connectorStrokeWidthPx;
  final alignmentEpsilonPx = style.connectorAlignmentEpsilonPx;
  final List<ui.Offset> vertices;
  final bool degenerate;
  if ((cardScreen.dx - groundScreen.dx).abs() <= alignmentEpsilonPx) {
    vertices = [groundScreen, ui.Offset(groundScreen.dx, cardScreen.dy)];
    degenerate = true;
  } else {
    final midY = (groundScreen.dy + cardScreen.dy) / 2;
    vertices = [
      groundScreen,
      ui.Offset(groundScreen.dx, midY),
      ui.Offset(cardScreen.dx, midY),
      cardScreen,
    ];
    degenerate = false;
  }

  final bounds = _verticesBounds(vertices).inflate(strokeWidthPx / 2);
  final groundPixel = groundScreen - bounds.topLeft;
  final imageCenter = ui.Offset(bounds.width / 2, bounds.height / 2);

  return (
    vertices: vertices,
    degenerate: degenerate,
    bounds: bounds,
    iconOffset: imageCenter - groundPixel,
  );
}

ui.Rect _verticesBounds(List<ui.Offset> vertices) {
  var minX = vertices.first.dx;
  var maxX = vertices.first.dx;
  var minY = vertices.first.dy;
  var maxY = vertices.first.dy;
  for (final vertex in vertices.skip(1)) {
    minX = math.min(minX, vertex.dx);
    maxX = math.max(maxX, vertex.dx);
    minY = math.min(minY, vertex.dy);
    maxY = math.max(maxY, vertex.dy);
  }
  return ui.Rect.fromLTRB(minX, minY, maxX, maxY);
}

// ── Decomposition ────────────────────────────────────────────────────────

/// One drawable piece of a connector.
///
/// [corner] is a single quarter-arc image reused at all four turn
/// orientations via `icon-rotate`, since they are 90° rotations of each
/// other. The two runs are separate images only because their lengths
/// differ; a stepped connector's two verticals are always equal, so one
/// vertical image serves both ends of it.
enum ConnectorPart { verticalRun, horizontalRun, corner }

/// A connector piece placed relative to the ground point: which [part] to
/// draw, how long it is if it is a run, how far to rotate it if it is a
/// corner, and where its centre sits.
///
/// [centreOffset] is a screen-pixel vector from the ground marker's own
/// projected position, y negative upward — the vector a symbol feature
/// anchored at the seed passes to `icon-offset`. Every piece of one
/// connector therefore shares an anchor and differs only in this offset.
typedef ConnectorPiece = ({
  ConnectorPart part,
  double lengthPx,
  double rotationDegrees,
  ui.Offset centreOffset,
});

/// Splits the stepped elbow between [groundScreen] and [cardScreen] into the
/// pieces that draw it.
///
/// Drawing a connector as one rasterised image wastes almost all of it: the
/// bitmap is sized to the elbow's bounding box while the strokes occupy a
/// percent or two of that area, and every transparent pixel is resident for
/// the session because registered images are never freed. Split into strips
/// the same connector costs a fortieth of the pixels, and the corners become
/// one shared image rather than part of every marker's own bitmap.
///
/// Within [MarkerStyle.connectorAlignmentEpsilonPx] of vertical the step is
/// dropped and the result is a single full-length run. Both run lengths are
/// clamped at zero, so endpoints closer together than the corner radius
/// degenerate to bare corners rather than negative-length strips.
List<ConnectorPiece> decomposeConnectorElbow({
  required ui.Offset groundScreen,
  required ui.Offset cardScreen,
  MarkerStyle style = kMarkerStyle,
}) {
  final dx = cardScreen.dx - groundScreen.dx;
  final dy = cardScreen.dy - groundScreen.dy;
  final radius = style.connectorCornerRadiusPx;

  if (dx.abs() <= style.connectorAlignmentEpsilonPx) {
    return [
      (
        part: ConnectorPart.verticalRun,
        lengthPx: dy.abs(),
        rotationDegrees: 0,
        centreOffset: ui.Offset(0, dy / 2),
      ),
    ];
  }

  // The step sits at the midpoint of the vertical distance, so a ground
  // point that projects above its card produces the exact mirror with no
  // branch of its own.
  final midY = dy / 2;
  final runLength = math.max(0.0, midY.abs() - radius);
  final horizontalLength = math.max(0.0, dx.abs() - 2 * radius);
  final verticalSign = midY.isNegative ? -1.0 : 1.0;
  final horizontalSign = dx.isNegative ? -1.0 : 1.0;

  return [
    (
      part: ConnectorPart.verticalRun,
      lengthPx: runLength,
      rotationDegrees: 0,
      centreOffset: ui.Offset(0, verticalSign * runLength / 2),
    ),
    (
      part: ConnectorPart.corner,
      lengthPx: 0,
      rotationDegrees: _cornerRotation(
        verticalSign: verticalSign,
        horizontalSign: horizontalSign,
        atGroundEnd: true,
      ),
      centreOffset: ui.Offset(0, midY),
    ),
    (
      part: ConnectorPart.horizontalRun,
      lengthPx: horizontalLength,
      rotationDegrees: 0,
      centreOffset: ui.Offset(dx / 2, midY),
    ),
    (
      part: ConnectorPart.corner,
      lengthPx: 0,
      rotationDegrees: _cornerRotation(
        verticalSign: verticalSign,
        horizontalSign: horizontalSign,
        atGroundEnd: false,
      ),
      centreOffset: ui.Offset(dx, midY),
    ),
    (
      part: ConnectorPart.verticalRun,
      lengthPx: runLength,
      rotationDegrees: 0,
      centreOffset: ui.Offset(dx, dy - verticalSign * runLength / 2),
    ),
  ];
}

/// Rotation for one turn of the step, in degrees clockwise.
///
/// The base image is the quarter arc joining the run arriving from below to
/// the run leaving to the right. Each of the four turn orientations is that
/// arc at a multiple of 90°; the two ends of one step always turn opposite
/// ways, which is what [atGroundEnd] selects between.
double _cornerRotation({
  required double verticalSign,
  required double horizontalSign,
  required bool atGroundEnd,
}) {
  final goingUp = verticalSign < 0;
  final goingRight = horizontalSign > 0;
  if (atGroundEnd) {
    if (goingUp) return goingRight ? 0 : 270;
    return goingRight ? 90 : 180;
  }
  if (goingUp) return goingRight ? 180 : 90;
  return goingRight ? 270 : 0;
}

/// [lengthPx] rounded **up** to the next [bucketPx] multiple, so runs come
/// from a small shared set of registered strips rather than one composed per
/// marker per settle.
///
/// Rounding up rather than to nearest is deliberate: a piece anchored at its
/// corner end then over-reaches at the far end, which terminates under the
/// card or under the ground dot where the excess is hidden. Rounding down
/// would leave a visible gap at the corner instead.
double quantiseRunLength(double lengthPx, {required double bucketPx}) =>
    (lengthPx / bucketPx).ceil() * bucketPx;

// ── Registration and features ────────────────────────────────────────────

/// The one corner image, reused at all four turn orientations via
/// `icon-rotate`.
const String kConnectorCornerImage = 'connector-corner';

/// Registration name for the strip of quantised length [bucketPx]. Runs of
/// the same bucket share one image, which is what keeps the library bounded.
String connectorRunImageName(double lengthPx) =>
    'connector-run-${lengthPx.round()}';

/// Every connector image to register at style load: the shared corner plus
/// one strip per bucket up to [maxRunPx].
///
/// Bounded and registered once, rather than one bitmap per marker per
/// settle. At an 8px bucket over 400px that is fifty-one images totalling a
/// few hundred kilobytes, against tens of megabytes of per-settle bitmaps
/// that could never be freed.
List<String> connectorImageNames({
  required double maxRunPx,
  required double bucketPx,
}) => [
  kConnectorCornerImage,
  for (var length = bucketPx; length <= maxRunPx; length += bucketPx)
    connectorRunImageName(length),
];

/// The symbol features drawing one marker's connector.
///
/// Every piece is anchored at the seed's own coordinate and displaced by
/// `iconOffset`, so the whole connector moves as one when the projection
/// changes. [sortKey] is the marker's screen depth and is identical across
/// its pieces, so they draw as a unit against other markers rather than
/// interleaving; [seedId] rides along because culling groups by marker, and
/// two markers at equal depth would share a sort key.
///
/// Runs whose length quantises to zero are dropped — endpoints closer
/// together than the corner radius leave nothing to draw between the turns.
List<Map<String, dynamic>> connectorFeatures({
  required String seedId,
  required double seedLat,
  required double seedLng,
  required ScreenPoint groundScreen,
  required ScreenPoint cardScreen,
  required double sortKey,
  required double bucketPx,
  MarkerStyle style = kMarkerStyle,
}) {
  final pieces = decomposeConnectorElbow(
    groundScreen: ui.Offset(groundScreen.sx, groundScreen.sy),
    cardScreen: ui.Offset(cardScreen.sx, cardScreen.sy),
    style: style,
  );

  final features = <Map<String, dynamic>>[];
  for (final piece in pieces) {
    final String image;
    final double rotation;
    if (piece.part == ConnectorPart.corner) {
      image = kConnectorCornerImage;
      rotation = piece.rotationDegrees;
    } else {
      final bucket = quantiseRunLength(piece.lengthPx, bucketPx: bucketPx);
      if (bucket <= 0) continue;
      image = connectorRunImageName(bucket);
      rotation = piece.part == ConnectorPart.horizontalRun ? 90 : 0;
    }
    features.add({
      'type': 'Feature',
      'id': '$seedId-${features.length}',
      'geometry': {
        'type': 'Point',
        'coordinates': [seedLng, seedLat],
      },
      'properties': {
        'seedId': seedId,
        'iconImage': image,
        'iconOffset': [piece.centreOffset.dx, piece.centreOffset.dy],
        'iconRotate': rotation,
        'sortKey': sortKey,
      },
    });
  }
  return features;
}

// ── Piece rasterisation ──────────────────────────────────────────────────

/// One straight run of a connector: a solid strip one stroke wide and
/// [lengthPx] long, drawn vertically.
///
/// The horizontal run is this same image turned 90° by `icon-rotate`, so one
/// library of strips indexed by length serves both orientations. Ends are
/// square rather than rounded so a run meets a corner arc with no seam and
/// no overlap; the ends that terminate instead of joining sit under the card
/// or the ground dot.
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

/// The quarter arc joining two runs at a turn, on a square canvas whose
/// centre is the turn's own vertex.
///
/// Centring on the vertex is what lets one image cover all four turn
/// orientations: rotating a square about its centre by a multiple of 90°
/// maps the arc's quadrant onto each of the others, and the vertex — the
/// only point whose position a caller has to get right — never moves. The
/// three empty quadrants cost a few hundred transparent pixels against
/// registering four separate images.
///
/// The base orientation arrives from below the vertex and leaves to its
/// right, so the arc runs through the down-right quadrant between those two
/// tangent points.
Future<Uint8List> composeConnectorCornerImage({
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  final radius = style.connectorCornerRadiusPx;
  final stroke = style.connectorStrokeWidthPx;
  final side = math.max(1, ((2 * radius + stroke) * scale).ceil());

  final recorder = ui.PictureRecorder();
  final canvas =
      ui.Canvas(
          recorder,
          ui.Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
        )
        ..scale(scale)
        ..translate(radius + stroke / 2, radius + stroke / 2);

  // Curvature centre sits diagonally inside the turn, so the arc is tangent
  // to the vertical a radius below the vertex and to the horizontal a radius
  // to its right.
  final arcBounds = ui.Rect.fromCircle(
    center: ui.Offset(radius, radius),
    radius: radius,
  );
  canvas.drawArc(
    arcBounds,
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

/// Every connector image with its registration name, ready for `addImage`.
///
/// Named to match [connectorImageNames] by construction rather than by
/// convention: a strip registered under a name no feature asks for renders
/// nothing, and the failure is silent.
Future<List<({String name, Uint8List bytes, bool sdf})>>
composeConnectorImageSet({
  required double maxRunPx,
  required double bucketPx,
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  // Composed concurrently: the library is dozens of images and this runs at
  // style load, ahead of any content rendering, so serialising the encodes
  // would push first paint out by their sum rather than their max.
  final lengths = [
    for (var length = bucketPx; length <= maxRunPx; length += bucketPx) length,
  ];
  final composed = await Future.wait([
    composeConnectorCornerImage(style: style, scale: scale),
    for (final length in lengths)
      composeConnectorRunImage(lengthPx: length, style: style, scale: scale),
  ]);

  return [
    (name: kConnectorCornerImage, bytes: composed.first, sdf: false),
    for (var i = 0; i < lengths.length; i++)
      (
        name: connectorRunImageName(lengths[i]),
        bytes: composed[i + 1],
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

// ── Rasterisation ────────────────────────────────────────────────────────

/// Renders [computeConnectorElbowGeometry]'s path as PNG bytes sized to its
/// own `bounds` — never the whole screen — with rounded corners at the
/// step's two turns.
///
/// [scale] multiplies the output's pixel dimensions only, matching this
/// codebase's other symbol-image composers (`composeMarkerFrameSdfImage`,
/// `composeClusterPreviewImage`): every other parameter, and the
/// `ConnectorElbowGeometry` a caller derives separately, stays in logical
/// pixels.
Future<Uint8List> composeConnectorElbowImage({
  required ui.Offset groundScreen,
  required ui.Offset cardScreen,
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  final geometry = computeConnectorElbowGeometry(
    groundScreen: groundScreen,
    cardScreen: cardScreen,
    style: style,
  );
  final bounds = geometry.bounds;
  final width = (bounds.width * scale).ceil();
  final height = (bounds.height * scale).ceil();

  final recorder = ui.PictureRecorder();
  final canvas =
      ui.Canvas(
          recorder,
          ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        )
        ..scale(scale)
        ..translate(-bounds.left, -bounds.top);

  canvas.drawPath(
    _roundedElbowPath(geometry.vertices, style.connectorCornerRadiusPx),
    ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = style.connectorStrokeWidthPx
      ..strokeCap = ui.StrokeCap.round
      ..color = style.connectorColor,
  );

  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// Builds [vertices] into a path with a rounded turn at every interior
/// vertex, formed from a quadratic Bezier whose control point is the sharp
/// corner itself and whose endpoints sit [cornerRadiusPx] back along each
/// adjacent segment. That control point choice bulges the curve toward the
/// inside of the turn using only the three points around it, so the mirrored
/// step needs no clockwise/counterclockwise bookkeeping to round correctly.
///
/// Each turn's radius is clamped to half its shorter adjacent segment, which
/// also protects against normalising a zero-length segment — possible if the
/// two endpoints ever share a y — by skipping that corner's rounding
/// entirely rather than dividing by zero.
ui.Path _roundedElbowPath(List<ui.Offset> vertices, double cornerRadiusPx) {
  final path = ui.Path()..moveTo(vertices.first.dx, vertices.first.dy);

  for (var i = 1; i < vertices.length - 1; i++) {
    final prev = vertices[i - 1];
    final corner = vertices[i];
    final next = vertices[i + 1];
    final inLength = (corner - prev).distance;
    final outLength = (next - corner).distance;
    final radius = [
      cornerRadiusPx,
      inLength / 2,
      outLength / 2,
    ].reduce(math.min);

    final before = inLength < _minRoundableSegmentPx
        ? corner
        : corner + (prev - corner) / inLength * radius;
    final after = outLength < _minRoundableSegmentPx
        ? corner
        : corner + (next - corner) / outLength * radius;

    path
      ..lineTo(before.dx, before.dy)
      ..quadraticBezierTo(corner.dx, corner.dy, after.dx, after.dy);
  }

  final last = vertices.last;
  path.lineTo(last.dx, last.dy);
  return path;
}

const _minRoundableSegmentPx = 1e-6;
