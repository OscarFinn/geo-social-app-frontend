import 'dart:ui' as ui;

import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/utils/geo_utils.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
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

/// The pooled `addImage` name for preview image [slot] — stable across
/// reclusters; only the bytes registered under it change (see
/// `MapSceneRenderer`).
String previewSlotName(int slot) => 'preview-$slot';

/// The card symbol feature for [marker] — drawn at its centroid, not the
/// seed. Every card form is a plain raster bitmap
/// now (photo cards and resolved text cards alike composed through the same
/// pooled-slot pipeline, `previewSlotName`), so they all draw through one
/// `iconImage` property on one layer and sort against each other by screen
/// depth — a native SDF/text GPU pass could never be depth-compared against
/// a raster one. `part: 'card'` is what `kCardLayer`'s filter (and
/// [dotFeature]'s own `'dot'` tag) use to split the two kinds back out of
/// the shared source.
///
/// A photo form always names its slot. A text form names its slot once
/// [TextMarker.slot] is non-null (the composed bitmap has landed); while
/// null it falls back to the shared, statically-registered loading skeleton
/// frame — the one text card state that never occupies a pooled slot.
///
/// [SceneMarker.offscreen] marks a marker the camera cannot see, which the
/// card layer renders translucent. Always emitted, never omitted when false:
/// the layer's opacity expression branches on it, and a `case` over an
/// absent property has no boolean to test.
Map<String, dynamic> cardFeature(SceneMarker marker) {
  final iconImage = switch (marker.form) {
    PhotoMarker(:final slot) => previewSlotName(slot),
    TextMarker(:final slot) =>
      slot != null ? previewSlotName(slot) : kMarkerFrameTextSkeletonImage,
  };
  return {
    'type': 'Feature',
    'id': marker.id,
    'geometry': {
      'type': 'Point',
      'coordinates': [marker.centroidLng, marker.centroidLat],
    },
    'properties': {
      'iconImage': iconImage,
      'part': 'card',
      'offscreen': marker.offscreen,
    },
  };
}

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

/// The ground-tie dot at [marker]'s seed's real GPS coordinate — emitted
/// alongside its [cardFeature] into the same source, so a cluster without a
/// marker draws no dot either. `kMarkerDotLayer` filters this feature out of
/// the shared source by its `part` tag.
Map<String, dynamic> dotFeature(SceneMarker marker) => {
  'type': 'Feature',
  'id': marker.id,
  'geometry': {
    'type': 'Point',
    'coordinates': [marker.seedLng, marker.seedLat],
  },
  'properties': const {'part': 'dot'},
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
