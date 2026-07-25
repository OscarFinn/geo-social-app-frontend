/// Drives the vector patina pipeline's entire map-controller side (see
/// `docs/patina-vector-plan.md`, "map_screen integration" and "Publish
/// topology"): applies every published `Map<int, PatinaShardFrame>` snapshot
/// diff from [patinaVectorOverlayProvider] to the controller as GeoJSON
/// source/layer operations, translates the engine's plain expression records
/// ([PatinaShardPaint]) into plugin [FillLayerProperties]/
/// [LineLayerProperties] — the one place that translation happens, keeping
/// `core/engines/patina_render/` free of any `maplibre_gl` dependency — and
/// captures each settle's screen-corner/ground pairs
/// ([capturePatinaCornerPairs]) for [patinaVectorOverlayProvider]'s own
/// `onCameraIdle` to fit its view quad from. `map_screen` owns the
/// controller and the map lifecycle callbacks; it hands both to this binding
/// at each call rather than the binding keeping one of its own.
library;

import 'dart:async';
import 'dart:math';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_layer_style.dart';
import 'package:geo_social/core/engines/patina_render/shard_geojson.dart';
import '../patina_vector_overlay_provider.dart';

/// Douglas-Peucker simplification tolerance every shard GeoJSON source is
/// created with. geojson-vt scales it per zoom (`tolerance / (2^z ·
/// extent)`), so at leaf zooms the effect is centimetres — below the ~30cm
/// precision of the z15 source MVT — while a zero value disables
/// simplification at every pyramid level, retaining a full-resolution copy
/// of all shard geometry per generated zoom: the dominant native-heap cost
/// of the whole pipeline. Never set 0.0 for fidelity — leaf vertices are
/// already exact to source precision at any small value. Tunable per
/// binding via [PatinaVectorBinding.geojsonTolerance]; this only sets the
/// default.
const double kDefaultPatinaGeojsonTolerance = 0.375;

/// Tile-edge buffer every shard GeoJSON source is created with, in units
/// where 512 spans a full tile: each generated tile stores geometry this
/// far past its own edges, so the plugin default (128 — 25% per side,
/// 2.25x each tile's area) duplicates near-edge features and their
/// property maps at every pyramid level. Patina geometry is hex-clipped
/// and its widest stroke is a road a few px across, so a thin margin
/// (tens of metres at data zooms) covers stroke bleed at internal tile
/// seams without the duplication.
const double kDefaultPatinaGeojsonBuffer = 8;

/// A shard's four published strata, in the order their layers are added —
/// each anchored `belowLayerId: kFarLayer`, so the last-added stratum ends
/// up painted directly below it and the earlier ones progressively further
/// down; this order matches the live basemap style's own ground → road →
/// building → waterway paint order (`docs/patina-vector-plan.md`, "Publish
/// topology").
enum _PatinaShardStratum { ground, road, building, waterway }

const _kPatinaShardStrata = [
  _PatinaShardStratum.ground,
  _PatinaShardStratum.road,
  _PatinaShardStratum.building,
  _PatinaShardStratum.waterway,
];

/// [shardId]'s single published GeoJSON source id — centralised here so an
/// id never collides across shards. Every stratum's own layer reads this
/// same source, filtered down by [_filterFor].
String _patinaShardSourceId(int shardId) => 'patina-shard-$shardId';

/// [shardId]/[stratum]'s own layer id — the shared source id plus the
/// stratum's own name, so the four layers reading one source still stay
/// distinct.
String _patinaShardLayerId(int shardId, _PatinaShardStratum stratum) =>
    '${_patinaShardSourceId(shardId)}-${stratum.name}-layer';

/// [stratum]'s own class-membership filter — restricts its layer to the
/// subset of the shard's single combined source that belongs to it (see
/// `patina_layer_style.dart`'s stratum filter builders).
List<Object> _filterFor(_PatinaShardStratum s) => switch (s) {
  _PatinaShardStratum.ground => kPatinaGroundFillFilter,
  _PatinaShardStratum.road => kPatinaRoadLineFilter,
  _PatinaShardStratum.building => kPatinaBuildingFillFilter,
  _PatinaShardStratum.waterway => kPatinaWaterwayLineFilter,
};

/// [paint]'s per-stratum layer properties, always colour bundled with width
/// for the two line strata — `setLayerProperties` serialises every field
/// including nulls, so a colour-only update would reset width to the style
/// default (`patina_layer_style.dart`'s [PatinaLinePaint] doc).
LayerProperties _layerPropertiesFor(
  PatinaShardPaint paint,
  _PatinaShardStratum s,
) => switch (s) {
  _PatinaShardStratum.ground => FillLayerProperties(
    fillColor: paint.groundFillColor,
  ),
  _PatinaShardStratum.building => FillLayerProperties(
    fillColor: paint.buildingFillColor,
  ),
  _PatinaShardStratum.road => LineLayerProperties(
    lineColor: paint.roadLine.lineColor,
    lineWidth: paint.roadLine.lineWidth,
  ),
  _PatinaShardStratum.waterway => LineLayerProperties(
    lineColor: paint.waterwayLine.lineColor,
    lineWidth: paint.waterwayLine.lineWidth,
  ),
};

/// Owns the vector patina pipeline's map-controller wiring. Constructed once
/// per map session; every method takes the live [MapLibreMapController]
/// explicitly, so this binding never risks acting on a stale one.
class PatinaVectorBinding {
  PatinaVectorBinding({
    required this.readPublished,
    this.geojsonTolerance = kDefaultPatinaGeojsonTolerance,
    this.geojsonBuffer = kDefaultPatinaGeojsonBuffer,
  });

  /// Reads the live [patinaVectorOverlayProvider] snapshot — a closure
  /// rather than a captured value, so [onStyleLoaded] always re-adds
  /// whatever is currently published rather than a stale snapshot from
  /// construction time.
  final Map<int, PatinaShardFrame> Function() readPublished;

  /// Simplification tolerance every shard source is created with — see
  /// [kDefaultPatinaGeojsonTolerance].
  final double geojsonTolerance;

  /// Tile-edge buffer every shard source is created with — see
  /// [kDefaultPatinaGeojsonBuffer].
  final double geojsonBuffer;

  /// The settle's four screen-corner/ground pairs [patinaVectorOverlayProvider]
  /// fits its view quad from: real `toLatLng` unprojections of the
  /// [viewportSize] corners when the plugin answers, otherwise [region]'s
  /// own corners (coarser axis-aligned coverage, never worse). A
  /// debug-only check compares the two against each other — the plugin's
  /// own [region] is itself the bbox of these same corners, so a
  /// disagreement beyond rounding means the screen points hit a different
  /// pixel space (logical vs device) than the native side assumed.
  Future<List<CornerPair>> capturePatinaCornerPairs(
    MapLibreMapController controller,
    LatLngBounds region,
    Size viewportSize,
    double devicePixelRatio,
  ) async {
    final w = viewportSize.width;
    final h = viewportSize.height;
    final screenPoints = [
      Point(0.0, 0.0),
      Point(w, 0.0),
      Point(0.0, h),
      Point(w, h),
    ];
    // The Android plugin's toLatLng takes device pixels where iOS takes
    // logical points — the span assert below trips at a ratio of exactly
    // devicePixelRatio when the wrong space is used. Only the native query
    // scales: the pair's screen side stays logical, so the fitted mapping
    // and every extent measured through it read in logical px on both
    // platforms.
    final queryScale = defaultTargetPlatform == TargetPlatform.android
        ? devicePixelRatio
        : 1.0;

    List<CornerPair>? pairs;
    try {
      final corners = await Future.wait([
        for (final p in screenPoints)
          controller.toLatLng(Point(p.x * queryScale, p.y * queryScale)),
      ]);
      pairs = [
        for (var i = 0; i < screenPoints.length; i++)
          (
            ground: (
              mx: mercatorXFraction(corners[i].longitude),
              my: mercatorYFraction(corners[i].latitude),
            ),
            screen: (sx: screenPoints[i].x, sy: screenPoints[i].y),
          ),
      ];
    } catch (_) {
      pairs = null;
    }
    pairs ??= _fallbackPatinaCornerPairs(region, w, h);

    final groundCorners = [for (final p in pairs) p.ground];
    final cornerMxSpan =
        groundCorners.map((g) => g.mx).reduce(max) -
        groundCorners.map((g) => g.mx).reduce(min);
    final cornerMySpan =
        groundCorners.map((g) => g.my).reduce(max) -
        groundCorners.map((g) => g.my).reduce(min);
    final regionMxSpan =
        mercatorXFraction(region.northeast.longitude) -
        mercatorXFraction(region.southwest.longitude);
    final regionMySpan =
        mercatorYFraction(region.southwest.latitude) -
        mercatorYFraction(region.northeast.latitude);
    final mismatch =
        (regionMxSpan > 0 &&
            (cornerMxSpan - regionMxSpan).abs() / regionMxSpan > 0.2) ||
        (regionMySpan > 0 &&
            (cornerMySpan - regionMySpan).abs() / regionMySpan > 0.2);
    if (mismatch) {
      assert(
        false,
        'patina corner span ($cornerMxSpan x $cornerMySpan) disagrees with '
        'getVisibleRegion span ($regionMxSpan x $regionMySpan) by more than '
        '20% — the screen points passed to toLatLng are likely in a '
        'different pixel space (logical vs device) than getVisibleRegion '
        'assumes.',
      );
    }

    return pairs;
  }

  /// [region]'s own corners as corner pairs — axis-aligned coverage from
  /// the region alone, used when the corner query's `toLatLng` unprojection
  /// fails.
  List<CornerPair> _fallbackPatinaCornerPairs(
    LatLngBounds region,
    double w,
    double h,
  ) {
    final minLat = region.southwest.latitude;
    final maxLat = region.northeast.latitude;
    final minLng = region.southwest.longitude;
    final maxLng = region.northeast.longitude;
    return [
      (
        ground: (mx: mercatorXFraction(minLng), my: mercatorYFraction(maxLat)),
        screen: (sx: 0.0, sy: 0.0),
      ),
      (
        ground: (mx: mercatorXFraction(maxLng), my: mercatorYFraction(maxLat)),
        screen: (sx: w, sy: 0.0),
      ),
      (
        ground: (mx: mercatorXFraction(minLng), my: mercatorYFraction(minLat)),
        screen: (sx: 0.0, sy: h),
      ),
      (
        ground: (mx: mercatorXFraction(maxLng), my: mercatorYFraction(minLat)),
        screen: (sx: w, sy: h),
      ),
    ];
  }

  /// Style-load init: a style reload drops every custom source/layer on the
  /// native side, so every currently published shard is re-added from
  /// [patinaVectorOverlayProvider]'s own live snapshot rather than diffed
  /// against a (now stale) previous one — assembling each shard's GeoJSON
  /// afresh from its [PatinaShardFrame.members] via [_addShard], the reason
  /// a published frame retains its packed geometry for its whole life
  /// rather than only until first add.
  Future<void> onStyleLoaded(MapLibreMapController controller) async {
    for (final frame in readPublished().values) {
      await _addShard(controller, frame);
    }
  }

  /// Applies one [patinaVectorOverlayProvider] publish against [controller]:
  /// diffs [previous] against [next] to drive the shard source/layer
  /// lifecycle — a new shard id adds, a same id at a bumped
  /// [PatinaShardFrame.paintVersion] recolours in place, a removed id tears
  /// down.
  void onPublishedFramesChanged(
    MapLibreMapController controller,
    Map<int, PatinaShardFrame> previous,
    Map<int, PatinaShardFrame> next,
  ) {
    unawaited(_applyDiff(controller, previous, next));
  }

  Future<void> _applyDiff(
    MapLibreMapController controller,
    Map<int, PatinaShardFrame> previous,
    Map<int, PatinaShardFrame> next,
  ) async {
    for (final entry in next.entries) {
      final prevFrame = previous[entry.key];
      if (prevFrame == null) {
        await _addShard(controller, entry.value);
      } else if (prevFrame.paintVersion != entry.value.paintVersion) {
        await _updateShardPaint(controller, entry.value);
      }
    }
    for (final shardId in previous.keys) {
      if (!next.containsKey(shardId)) {
        await _removeShard(controller, shardId);
      }
    }
  }

  Future<void> _addShard(
    MapLibreMapController controller,
    PatinaShardFrame frame,
  ) async {
    final sourceId = _patinaShardSourceId(frame.shardId);
    await controller.addSource(
      sourceId,
      GeojsonSourceProperties(
        data: assembleShardGeoJson(frame.members),
        tolerance: geojsonTolerance,
        buffer: geojsonBuffer,
      ),
    );
    for (final stratum in _kPatinaShardStrata) {
      await controller.addLayer(
        sourceId,
        _patinaShardLayerId(frame.shardId, stratum),
        _layerPropertiesFor(frame.paint, stratum),
        belowLayerId: kFarLayer,
        enableInteraction: false,
        filter: _filterFor(stratum),
      );
    }
  }

  Future<void> _updateShardPaint(
    MapLibreMapController controller,
    PatinaShardFrame frame,
  ) async {
    for (final stratum in _kPatinaShardStrata) {
      await controller.setLayerProperties(
        _patinaShardLayerId(frame.shardId, stratum),
        _layerPropertiesFor(frame.paint, stratum),
      );
    }
  }

  Future<void> _removeShard(
    MapLibreMapController controller,
    int shardId,
  ) async {
    for (final stratum in _kPatinaShardStrata) {
      await controller.removeLayer(_patinaShardLayerId(shardId, stratum));
    }
    await controller.removeSource(_patinaShardSourceId(shardId));
  }
}
