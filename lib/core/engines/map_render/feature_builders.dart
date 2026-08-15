import 'dart:ui' as ui;

import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/utils/geo_utils.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/mercator.dart';

/// The ring colour at [t] along the ramp — 0 is [outer], 1 is [inner] — as
/// the `#RRGGBB` a layer property takes.
///
/// Interpolated in OKLCH rather than between the two hex values: an RGB walk
/// between a blue and a green passes through desaturated mud, where OKLCH
/// holds chroma across the arc. `lerpOklch` takes the shortest hue path and
/// `oklchToSrgb` clamps back into gamut.
String _rampColorHex(ui.Color outer, ui.Color inner, double t) {
  final colour = oklchToSrgb(
    lerpOklch(srgbToOklch(outer), srgbToOklch(inner), t),
  );
  String channel(double v) =>
      (v * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
  return '#${channel(colour.r)}${channel(colour.g)}${channel(colour.b)}'
      .toUpperCase();
}

Map<String, dynamic> farFeature(FarCell c) => {
  'type': 'Feature',
  'id': c.cellId,
  'geometry': {
    'type': 'Point',
    'coordinates': [c.lng, c.lat],
  },
  'properties': {'patina': c.patina, 'pulse': c.pulse},
};

Map<String, dynamic> pinFeature(double lat, double lng) => {
  'type': 'Feature',
  'geometry': {
    'type': 'Point',
    'coordinates': [lng, lat],
  },
  'properties': const {},
};

Map<String, dynamic> pinRadiusFeature(double anchorLat, double anchorLng) => {
  'type': 'Feature',
  'geometry': {
    'type': 'Point',
    'coordinates': [anchorLng, anchorLat],
  },
  'properties': {
    'coverPx': coverPxFromMetres(kMaxPinDistanceMetres, anchorLat),
  },
};

/// [quad] cut into [bands] ground polygons (see [quadBands]), nearest first,
/// each carrying its own index and a `bandColor` stepping evenly from
/// [nearColor] to [farColor] along the same OKLCH ramp the hull rings walk.
///
/// Colour is baked per feature rather than expressed as a layer expression
/// because it is a pure function of the band index, and the source is
/// rewritten whenever the quad moves anyway.
List<Map<String, dynamic>> viewQuadBandFeatures(
  List<GroundPoint> quad, {
  required int bands,
  required ui.Color nearColor,
  required ui.Color farColor,
}) {
  final rings = quadBands(quad, bands);
  return [
    for (var k = 0; k < rings.length; k++)
      {
        'type': 'Feature',
        'geometry': {
          'type': 'Polygon',
          'coordinates': [_closedLatLngRing(rings[k])],
        },
        'properties': {
          'band': k,
          'bandColor': _rampColorHex(nearColor, farColor, k / bands),
        },
      },
  ];
}

/// [ring]'s mercator-fraction points as a closed GeoJSON `[lng, lat]` ring.
List<List<double>> _closedLatLngRing(List<GroundPoint> ring) {
  final coords = [
    for (final p in ring)
      [lngDegFromMercatorXFraction(p.mx), latDegFromMercatorYFraction(p.my)],
  ];
  return [...coords, coords.first];
}

/// [quad]'s four ground corners as a closed polygon in lat/lng — the debug
/// capture's frozen view shape, drawn on the map plane so moving the camera
/// afterwards shows the bounds the on/off-screen split was taken against.
Map<String, dynamic> viewQuadFeature(List<GroundPoint> quad) => {
  'type': 'Feature',
  'geometry': {
    'type': 'Polygon',
    'coordinates': [_closedLatLngRing(quad)],
  },
  'properties': const <String, dynamic>{},
};

Map<String, dynamic> featureCollection(List<Map<String, dynamic>> features) => {
  'type': 'FeatureCollection',
  'features': features,
};

const _kEmptyFc = {
  'type': 'FeatureCollection',
  'features': <Map<String, dynamic>>[],
};

Map<String, dynamic> emptyFc() => _kEmptyFc;
