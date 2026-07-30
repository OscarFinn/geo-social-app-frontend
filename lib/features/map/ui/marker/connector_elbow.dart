/// Rasterisation for a cluster marker's ground-tie connector, plus this
/// feature's [MarkerStyle]-typed API over the engine-side geometry solver
/// (`core/engines/map_render/connector_geometry.dart`) that owns the actual
/// maths — [decomposeConnectorElbow]/[connectorFeatures] here are thin
/// wrappers converting [MarkerStyle] to the plain
/// [ConnectorGeometryStyle] that file takes, so every existing caller and
/// test keeps asking this file by name.
///
/// The composers below turn the engine's pieces into PNG bytes; nothing here
/// touches MapLibre or Riverpod.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/map_render/connector_geometry.dart'
    as geometry;
import 'package:geo_social/core/engines/map_render/connector_geometry.dart'
    show ConnectorPiece, ConnectorGeometryStyle;
import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show ScreenPoint;

import 'marker_style.dart';

export 'package:geo_social/core/engines/map_render/connector_geometry.dart'
    show
        ConnectorPart,
        ConnectorPiece,
        ConnectorGeometryStyle,
        quantiseRunLength,
        connectorCornerImageName,
        kConnectorTriangleImage,
        connectorRunImageName;

// ── Geometry (thin wrappers over the engine-side solver) ──────────────────

/// See `core/engines/map_render/connector_geometry.dart`'s function of the
/// same name — this converts [style] to the plain [ConnectorGeometryStyle]
/// it takes.
List<ConnectorPiece> decomposeConnectorElbow({
  required ui.Offset groundScreen,
  required ui.Offset cardScreen,
  required ui.Size frameSize,
  double cardScale = 1.0,
  MarkerStyle style = kMarkerStyle,
}) => geometry.decomposeConnectorElbow(
  groundScreen: groundScreen,
  cardScreen: cardScreen,
  frameSize: frameSize,
  cardScale: cardScale,
  style: style.connectorGeometryStyle,
);

/// See `core/engines/map_render/connector_geometry.dart`'s function of the
/// same name — this converts [style] to the plain [ConnectorGeometryStyle]
/// it takes.
List<String> connectorImageNames({MarkerStyle style = kMarkerStyle}) =>
    geometry.connectorImageNames(style.connectorGeometryStyle);

/// See `core/engines/map_render/connector_geometry.dart`'s function of the
/// same name — this converts [style] to the plain [ConnectorGeometryStyle]
/// it takes.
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
}) => geometry.connectorFeatures(
  seedId: seedId,
  groundScreen: groundScreen,
  cardScreen: cardScreen,
  cardAnchorLat: cardAnchorLat,
  cardAnchorLng: cardAnchorLng,
  frameSize: frameSize,
  sortKey: sortKey,
  unproject: unproject,
  symbolPerspectiveScale: symbolPerspectiveScale,
  style: style.connectorGeometryStyle,
  emissionDivisor: emissionDivisor,
);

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
        name: geometry.connectorCornerImageName(radii[i]),
        bytes: composed[i],
        sdf: false,
      ),
    (
      name: geometry.kConnectorTriangleImage,
      bytes: composed[radii.length],
      sdf: false,
    ),
    for (var i = 0; i < lengths.length; i++)
      (
        name: geometry.connectorRunImageName(lengths[i]),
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
