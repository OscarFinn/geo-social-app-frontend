/// This feature's [MarkerStyle]-typed API over the engine-side routing
/// solver (`core/engines/map_render/connector_geometry.dart`) that owns the
/// actual maths — [decomposeConnectorElbow] is a thin wrapper converting
/// [MarkerStyle] to the plain [ConnectorGeometryStyle] that file takes, so
/// every existing caller and test keeps asking this file by name.
library;

import 'dart:ui' as ui;

import 'package:geo_social/core/engines/map_render/connector_geometry.dart'
    as geometry;
import 'package:geo_social/core/engines/map_render/connector_geometry.dart'
    show ConnectorPiece, ConnectorGeometryStyle;

import 'marker_style.dart';

export 'package:geo_social/core/engines/map_render/connector_geometry.dart'
    show ConnectorPart, ConnectorPiece, ConnectorGeometryStyle;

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
