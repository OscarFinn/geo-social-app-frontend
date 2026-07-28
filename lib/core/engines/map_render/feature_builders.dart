import 'dart:ui' as ui;

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/utils/geo_utils.dart';
import 'package:geo_social/core/engines/map_render/hull_rings.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/mercator.dart';

/// hl values for the clusters/pins layer `circleColor` match expression.
/// 0 = default, 1 = in list, 2 = primary (current card).
const int hlDefault = 0;
const int hlInList = 1;
const int hlPrimary = 2;

int _hlFor(String id, Set<String> highlightIds, String? primaryId) =>
    id == primaryId
    ? hlPrimary
    : highlightIds.contains(id)
    ? hlInList
    : hlDefault;

/// The cluster's circle/hull feature (and the fallback circle for a
/// degenerate/hull-less cell) — drawn at the hull's centroid, not the seed,
/// so it stays centred over the marker regardless of which member led.
Map<String, dynamic> clusterFeature(
  MarkerCluster c,
  double centerLat, {
  required ui.Color outerColor,
  required ui.Color innerColor,
  required int spanBands,
  Set<String> highlightIds = const {},
  String? primaryId,
  double ringStepFraction = kDefaultHullRingStepFraction,
}) {
  final id = c.seed.id;
  final hl = _hlFor(id, highlightIds, primaryId);
  // A hulled cell draws its rings as scaled polygons; a hull-less one has only
  // a circle, and a circle layer can't hold more than one radius — so each
  // band's scale rides here as its own property for a layer to multiply the
  // base radius by. Absent past the cell's own band count, which is what those
  // layers filter on.
  final ringBands = c.hull.isEmpty ? hullRingBandCount(c.count) : 0;
  return {
    'type': 'Feature',
    'id': id,
    'geometry': {
      'type': 'Point',
      'coordinates': [c.centroid.lng, c.centroid.lat],
    },
    'properties': {
      'coverPx': coverPxFromMetres(c.spread, centerLat),
      'hl': hl,
      'hulled': c.hull.isNotEmpty,
      // Ring 0 of the ramp, matching the hulled cells' outline.
      'ringColor': _rampColorHex(
        outerColor,
        innerColor,
        hullRingRampT(ring: 0, bands: ringBands, spanBands: spanBands),
      ),
      for (var band = 1; band <= ringBands; band++) ...{
        'ringScale$band': hullRingScale(
          band: band,
          count: c.count,
          stepFraction: ringStepFraction,
        ),
        // Per band, since a circle layer can't read a `band` off the feature
        // the way the single hull ring layer does — same ramps either way.
        'ringFrac$band': ringBands == 1 ? 1.0 : (band - 1) / (ringBands - 1),
        'ringColor$band': _rampColorHex(
          outerColor,
          innerColor,
          hullRingRampT(ring: band, bands: ringBands, spanBands: spanBands),
        ),
      },
    },
  };
}

/// The hull-fill marker itself — a closed `Polygon` from [c]'s hull ring,
/// inflated about [MarkerCluster.centroid] by [MarkerCluster.hullScale]
/// (a no-op at the default `1.0`). Only ever called for a cell with a
/// non-empty hull; a degenerate cell has no polygon to draw and falls back
/// to [clusterFeature]'s circle instead.
Map<String, dynamic> clusterHullFeature(
  MarkerCluster c, {
  required ui.Color outerColor,
  required ui.Color innerColor,
  required int spanBands,
  Set<String> highlightIds = const {},
  String? primaryId,
}) {
  final id = c.seed.id;
  return {
    'type': 'Feature',
    'id': id,
    'geometry': {
      'type': 'Polygon',
      'coordinates': [_hullRing(c, c.hullScale)],
    },
    'properties': {
      'hl': _hlFor(id, highlightIds, primaryId),
      // Numeric, and present on every cell. [clusterFeature]'s own `count` is
      // a string for a text field and omitted below 2, so the two are not
      // interchangeable.
      'count': c.count,
      'density': c.density,
      'radius': c.radiusMetres,
      // The cell edge is ring 0 of the same ramp, so the outline carries the
      // count in its hue exactly as the rings inside it do.
      'ringColor': _rampColorHex(
        outerColor,
        innerColor,
        hullRingRampT(
          ring: 0,
          bands: hullRingBandCount(c.count),
          spanBands: spanBands,
        ),
      ),
    },
  };
}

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

/// [c]'s hull ring, closed, scaled about its centroid by [scale].
List<List<double>> _hullRing(MarkerCluster c, double scale) {
  List<double> lngLat(({double lat, double lng}) v) => [
    c.centroid.lng + scale * (v.lng - c.centroid.lng),
    c.centroid.lat + scale * (v.lat - c.centroid.lat),
  ];
  return [for (final v in c.hull) lngLat(v), lngLat(c.hull.first)];
}

typedef Ring = List<List<double>>;

/// The inner rings for [c] — one shrunk copy of its hull per power of ten
/// members past the first, each carrying the `band` its scale came from.
///
/// Band 1 is [clusterHullFeature]'s own ring and is not repeated here, so a
/// cell under ten members emits nothing. The `band` property is what lets the
/// fill and outline exclude these (`['!', ['has', 'band']]`) while the ring
/// layer takes only them.
List<Map<String, dynamic>> clusterHullRingFeatures(
  MarkerCluster c, {
  required double stepFraction,
  required ui.Color outerColor,
  required ui.Color innerColor,
  required int spanBands,
  Set<String> highlightIds = const {},
  String? primaryId,
}) {
  final bands = hullRingBandCount(c.count);
  final id = c.seed.id;
  final hl = _hlFor(id, highlightIds, primaryId);
  final List<Ring> rings = [];
  for (var band = 0; band <= bands; band++) {
    rings.add(
      _hullRing(
        c,
        c.hullScale *
            hullRingScale(
              band: band,
              count: c.count,
              stepFraction: stepFraction,
            ),
      ),
    );
  }
  return [
    for (var ring = 1; ring < rings.length; ring++)
      {
        'type': 'Feature',
        'id': id,
        'geometry': {
          'type': 'Polygon',
          'coordinates': [rings[ring - 1], rings[ring]],
        },
        'properties': {
          'hl': hl,
          'ring': ring,
          'count': c.count,
          // A lone ring has no span to sit on, so it takes the far end rather
          // than dividing by a zero span.
          'ring_frac': bands == 1 ? 1.0 : (ring - 1) / (bands - 1),
          'ringColor': _rampColorHex(
            outerColor,
            innerColor,
            hullRingRampT(ring: ring, bands: bands, spanBands: spanBands),
          ),
        },
      },
  ];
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

/// The card symbol feature for [marker] — drawn at its centroid (matching
/// [clusterFeature], not the seed). Every card form is a plain raster bitmap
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
