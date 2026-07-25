/// Drives the vector patina pipeline's entire map-controller side (see
/// `docs/patina-vector-plan.md`, "map_screen integration" and "Publish
/// topology") — structural sibling of `patina_overlay_binding.dart`'s
/// [PatinaOverlayBinding]: applies every published `Map<int,
/// PatinaShardFrame>` snapshot diff from [patinaVectorOverlayProvider] to
/// the controller as GeoJSON source/layer operations, and translates the
/// engine's plain expression records ([PatinaShardPaint]) into plugin
/// [FillLayerProperties]/[LineLayerProperties] — the one place that
/// translation happens, keeping `core/engines/patina_render/` free of any
/// `maplibre_gl` dependency. `map_screen` owns the controller and the map
/// lifecycle callbacks; it hands both to this binding at each call rather
/// than the binding keeping one of its own.
library;

import 'dart:async';

import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/map_render/map_sources.dart';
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
/// down; this order reproduces the bitmap compositor's own ground → road →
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
