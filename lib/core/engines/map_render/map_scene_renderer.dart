import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart';
import 'package:geo_social/core/engines/map_render/hull_rings.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/scene_diff.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/observability/settle_profile.dart';

// ── GeoJsonSink ───────────────────────────────────────────────────────────────

abstract interface class GeoJsonSink {
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc);

  /// Registers [bytes] under the pooled image name [name] (an `addImage`
  /// call). The plugin has no `removeImage`, so [MapSceneRenderer] reuses a
  /// fixed pool of names across a session rather than ever freeing one.
  Future<void> addImage(String name, Uint8List bytes);
}

// ── MapSceneRenderer ──────────────────────────────────────────────────────────

class MapSceneRenderer {
  MapSceneRenderer(
    this._sink, {
    this.hullRingStepFraction = kDefaultHullRingStepFraction,
    this.hullRingOuterColor = const ui.Color(0xFF0072A1),
    this.hullRingInnerColor = const ui.Color(0xFF00A17F),
    this.hullRingSpanBands = kDefaultHullRingSpanBands,
  });

  final GeoJsonSink _sink;

  // patina-migration: cluster hulls/rings paint through the engine's native
  // hull surface now (hulls_binding.dart's HullsBinding), not this GeoJSON
  // pipeline — these four fields are unread by _send, kept as constructor
  // parameters for the callers that still construct this renderer.
  final double hullRingStepFraction;
  final ui.Color hullRingOuterColor;
  final ui.Color hullRingInnerColor;
  final int hullRingSpanBands;

  // Per-source applied state — updated after each successful send so a
  // partial failure leaves the next diff correct for the sources that did land.
  List<MarkerCluster> _appliedClusters = const [];
  List<FarCell> _appliedFar = const [];
  double? _appliedPinLat;
  double? _appliedPinLng;
  double? _appliedPinAnchorLat;
  double? _appliedPinAnchorLng;
  List<SceneMarker> _appliedMarkers = const [];

  // Last bytes actually registered per slot — an addImage call only fires
  // when a slot's bytes differ from this, so a slot whose seed's thumbnail
  // hasn't changed since the last apply isn't re-registered.
  Map<String, Uint8List> _registeredPreviewImages = const {};

  // Latest-wins queue — a second apply() arriving mid-send is held in
  // _pending and dispatched after the in-flight send finishes.
  MapScene? _pending;
  bool _busy = false;

  Future<void> apply(MapScene next) async {
    _pending = next;
    if (_busy) return;
    _busy = true;
    try {
      while (_pending != null) {
        final scene = _pending!;
        _pending = null;
        await _send(scene);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _send(MapScene scene) async {
    // Cluster circles/hulls no longer paint through this GeoJSON pipeline —
    // the engine's native hull surface renders them (`hulls_binding.dart`,
    // `HullsBinding`). `clustersChanged` survives here only to gate the
    // marker-card republish below, which still needs to know when the
    // cluster set itself moved.
    final clustersChanged = !clustersSame(scene.clusters, _appliedClusters);
    if (clustersChanged) _appliedClusters = scene.clusters;

    // Slot registration precedes the card feature referencing it: a slot's
    // bytes only re-register when they actually changed, since the pooled
    // name persists across reclusters (the plugin has no removeImage).
    var registeredNew = false;
    for (final entry in scene.previewImages.entries) {
      if (_registeredPreviewImages[entry.key] != entry.value) {
        await _sink.addImage(entry.key, entry.value);
        registeredNew = true;
      }
    }
    _registeredPreviewImages = scene.previewImages;

    // One source for both card forms and their ground dots, in marker-list
    // order: MapLibre's symbolZOrder sort is scoped to a single layer, so a
    // photo card can only be depth-compared against a text card when both
    // draw through the same one. Each marker's dot rides in right after its
    // card — `kMarkerDotLayer` filters it back out by its `part` tag — so a
    // cluster without a marker draws no dot either. registeredNew forces the
    // source through even when markers are unchanged: a symbol laid out
    // against a then-missing or since-replaced image name doesn't re-resolve
    // on its own, so without a fresh source set the card stays blank (or
    // stale) until the next recluster.
    final cardMarkersChanged = !markersSame(scene.markers, _appliedMarkers);
    if (clustersChanged || cardMarkersChanged || registeredNew) {
      await _publish(
        kMarkerSource,
        () => scene.markers.isEmpty
            ? emptyFc()
            : featureCollection([
                for (final m in scene.markers) ...[
                  cardFeature(m),
                  dotFeature(m),
                ],
              ]),
      );
    }
    _appliedMarkers = scene.markers;

    if (!farSame(scene.far, _appliedFar)) {
      await _publish(
        kFarSource,
        () => scene.far.isEmpty
            ? emptyFc()
            : featureCollection([for (final c in scene.far) farFeature(c)]),
      );
      _appliedFar = scene.far;
    }

    if (scene.pinLat != _appliedPinLat || scene.pinLng != _appliedPinLng) {
      await _publish(
        kPinSource,
        () => scene.pinLat == null || scene.pinLng == null
            ? emptyFc()
            : featureCollection([pinFeature(scene.pinLat!, scene.pinLng!)]),
      );
      _appliedPinLat = scene.pinLat;
      _appliedPinLng = scene.pinLng;
    }

    if (scene.pinAnchorLat != _appliedPinAnchorLat ||
        scene.pinAnchorLng != _appliedPinAnchorLng) {
      await _publish(
        kPinRadiusSource,
        () => scene.pinAnchorLat == null || scene.pinAnchorLng == null
            ? emptyFc()
            : featureCollection([
                pinRadiusFeature(scene.pinAnchorLat!, scene.pinAnchorLng!),
              ]),
      );
      _appliedPinAnchorLat = scene.pinAnchorLat;
      _appliedPinAnchorLng = scene.pinAnchorLng;
    }
  }

  /// Every `setGeoJson` call funnels through here so [build]'s cost — the
  /// list comprehension plus `featureCollection` wrap — is timed per source
  /// id from one place rather than at each call site.
  Future<void> _publish(
    String sourceId,
    Map<String, dynamic> Function() build,
  ) {
    if (!settleProfiler.enabled) return _sink.setGeoJson(sourceId, build());
    final stopwatch = Stopwatch()..start();
    final fc = build();
    stopwatch.stop();
    settleProfiler.recordFeatureBuild(
      sourceId: sourceId,
      durationMs: stopwatch.elapsedMicroseconds / 1000,
    );
    return _sink.setGeoJson(sourceId, fc);
  }
}
