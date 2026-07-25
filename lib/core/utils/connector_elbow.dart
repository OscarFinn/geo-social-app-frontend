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
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

// ── Tunables ─────────────────────────────────────────────────────────────

/// Connector line width. Tunable.
const double kConnectorElbowStrokeWidthPx = 3.0;

/// Radius of the elbow's two turns, independent of stroke width. Tunable.
const double kConnectorElbowCornerRadiusPx = 6.0;

/// Connector line colour. Tunable.
const ui.Color kConnectorElbowColor = ui.Color(0xFFFFFFFF);

/// Below this horizontal separation the two endpoints are treated as
/// vertically stacked: the step is dropped rather than drawn as a
/// barely-visible, near-vertical slant. Tunable.
const double kConnectorElbowAlignmentEpsilonPx = 2.0;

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
  double strokeWidthPx = kConnectorElbowStrokeWidthPx,
  double alignmentEpsilonPx = kConnectorElbowAlignmentEpsilonPx,
}) {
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
  double scale = 1.0,
  double strokeWidthPx = kConnectorElbowStrokeWidthPx,
  double cornerRadiusPx = kConnectorElbowCornerRadiusPx,
  ui.Color color = kConnectorElbowColor,
  double alignmentEpsilonPx = kConnectorElbowAlignmentEpsilonPx,
}) async {
  final geometry = computeConnectorElbowGeometry(
    groundScreen: groundScreen,
    cardScreen: cardScreen,
    strokeWidthPx: strokeWidthPx,
    alignmentEpsilonPx: alignmentEpsilonPx,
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
    _roundedElbowPath(geometry.vertices, cornerRadiusPx),
    ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = strokeWidthPx
      ..strokeCap = ui.StrokeCap.round
      ..color = color,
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
