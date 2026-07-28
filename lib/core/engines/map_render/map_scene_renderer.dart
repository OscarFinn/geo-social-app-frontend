import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart';
import 'package:geo_social/core/engines/map_render/hull_rings.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/scene_diff.dart';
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

  /// Forwarded to [clusterHullRingFeatures] for every hulled cell.
  final double hullRingStepFraction;

  /// Ends of the ring colour ramp, and how many bands it spans before
  /// saturating — all three forwarded to the feature builders.
  final ui.Color hullRingOuterColor;
  final ui.Color hullRingInnerColor;
  final int hullRingSpanBands;

  // Per-source applied state — updated after each successful send so a
  // partial failure leaves the next diff correct for the sources that did land.
  List<MarkerCluster> _appliedClusters = const [];
  List<MarkerCluster> _appliedGhostClusters = const [];
  List<FarCell> _appliedFar = const [];
  String? _appliedPrimaryId;
  Set<String> _appliedHighlightIds = const {};
  double? _appliedPinLat;
  double? _appliedPinLng;
  double? _appliedPinAnchorLat;
  double? _appliedPinAnchorLng;
  Map<String, int> _appliedPreviewSlots = const {};
  Set<String> _appliedTextMarkerSeeds = const {};
  Map<String, String> _appliedSeedSnippets = const {};
  Set<String> _appliedOffscreenSeeds = const {};

  // Last bytes actually registered per slot — an addImage call only fires
  // when a slot's bytes differ from this, so a slot whose seed's thumbnail
  // hasn't changed since the last apply isn't re-registered.
  Map<int, Uint8List> _registeredPreviewImages = const {};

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
    final clustersChanged = !clustersSame(scene.clusters, _appliedClusters);
    final highlightChanged = !highlightSame(
      scene.primaryId,
      _appliedPrimaryId,
      scene.highlightIds,
      _appliedHighlightIds,
    );

    if (clustersChanged || highlightChanged) {
      await _publish(
        kClustersSource,
        () => scene.clusters.isEmpty
            ? emptyFc()
            : featureCollection([
                for (final c in scene.clusters)
                  clusterFeature(
                    c,
                    scene.centerLat,
                    highlightIds: scene.highlightIds,
                    primaryId: scene.primaryId,
                    ringStepFraction: hullRingStepFraction,
                    outerColor: hullRingOuterColor,
                    innerColor: hullRingInnerColor,
                    spanBands: hullRingSpanBands,
                  ),
              ]),
      );
      // The hull depends on the same inputs as the circle/label feature
      // above, so it rides the same changed-check rather than a separate one.
      await _publish(kClusterHullSource, () {
        final hullFeatures = [
          for (final c in scene.clusters)
            if (c.hull.isNotEmpty) ...[
              clusterHullFeature(
                c,
                highlightIds: scene.highlightIds,
                primaryId: scene.primaryId,
                outerColor: hullRingOuterColor,
                innerColor: hullRingInnerColor,
                spanBands: hullRingSpanBands,
              ),
              ...clusterHullRingFeatures(
                c,
                stepFraction: hullRingStepFraction,
                outerColor: hullRingOuterColor,
                innerColor: hullRingInnerColor,
                spanBands: hullRingSpanBands,
                highlightIds: scene.highlightIds,
                primaryId: scene.primaryId,
              ),
            ],
        ];
        return hullFeatures.isEmpty
            ? emptyFc()
            : featureCollection(hullFeatures);
      });
      _appliedClusters = scene.clusters;
      _appliedPrimaryId = scene.primaryId;
      _appliedHighlightIds = scene.highlightIds;
    }

    // The ground-tie dot, at every cluster's seed regardless of whether it
    // holds a preview — rides clustersChanged alone, since dots carry no
    // highlight state.
    if (clustersChanged) {
      await _publish(
        kDotSource,
        () => scene.clusters.isEmpty
            ? emptyFc()
            : featureCollection([
                for (final c in scene.clusters) dotFeature(c),
              ]),
      );
    }

    // Slot registration precedes the preview feature referencing it: a
    // slot's bytes only re-register when they actually changed, since the
    // pooled name persists across reclusters (the plugin has no removeImage).
    var registeredNew = false;
    for (final entry in scene.previewImages.entries) {
      if (_registeredPreviewImages[entry.key] != entry.value) {
        await _sink.addImage(previewSlotName(entry.key), entry.value);
        registeredNew = true;
      }
    }
    _registeredPreviewImages = scene.previewImages;

    final previewSlotsChanged = !previewSlotsSame(
      scene.previewSlots,
      _appliedPreviewSlots,
    );
    // registeredNew forces the source through even when slots are unchanged:
    // a symbol laid out against a then-missing or since-replaced image name
    // doesn't re-resolve on its own, so without a fresh source set the
    // preview stays blank (or stale) until the next recluster.
    final offscreenChanged = !seedSetSame(
      scene.offscreenSeeds,
      _appliedOffscreenSeeds,
    );
    if (clustersChanged ||
        previewSlotsChanged ||
        registeredNew ||
        offscreenChanged) {
      final previewClusters = [
        for (final c in scene.clusters)
          if (scene.previewSlots.containsKey(c.seed.id)) c,
      ];
      await _publish(
        kPreviewSource,
        () => previewClusters.isEmpty
            ? emptyFc()
            : featureCollection([
                for (final c in previewClusters)
                  previewFeature(
                    c,
                    scene.previewSlots[c.seed.id]!,
                    offscreen: scene.offscreenSeeds.contains(c.seed.id),
                  ),
              ]),
      );

      _appliedPreviewSlots = scene.previewSlots;
    }

    // Text-only clusters render no bitmap at all — a shared registered frame
    // image plus the layer's own `textField`, so unlike the preview source
    // above there is no per-slot addImage step to gate a republish on.
    if (clustersChanged ||
        offscreenChanged ||
        !seedSetSame(scene.textMarkerSeeds, _appliedTextMarkerSeeds) ||
        !seedSnippetsSame(scene.seedSnippets, _appliedSeedSnippets)) {
      final textMarkerClusters = [
        for (final c in scene.clusters)
          if (scene.textMarkerSeeds.contains(c.seed.id)) c,
      ];
      await _publish(
        kTextMarkerSource,
        () => textMarkerClusters.isEmpty
            ? emptyFc()
            : featureCollection([
                for (final c in textMarkerClusters)
                  textMarkerFeature(
                    c,
                    resolved: scene.seedSnippets.containsKey(c.seed.id),
                    text: scene.seedSnippets[c.seed.id] ?? '',
                    offscreen: scene.offscreenSeeds.contains(c.seed.id),
                  ),
              ]),
      );
      _appliedTextMarkerSeeds = scene.textMarkerSeeds;
      _appliedSeedSnippets = scene.seedSnippets;
    }
    _appliedOffscreenSeeds = scene.offscreenSeeds;

    // Ghosts carry no highlight state — they're never in the panel list or
    // the card, so the plain feature (hl defaults to 0) is always correct.
    if (!clustersSame(scene.ghostClusters, _appliedGhostClusters)) {
      await _publish(
        kGhostClustersSource,
        () => scene.ghostClusters.isEmpty
            ? emptyFc()
            : featureCollection([
                for (final c in scene.ghostClusters)
                  clusterFeature(
                    c,
                    scene.centerLat,
                    outerColor: hullRingOuterColor,
                    innerColor: hullRingInnerColor,
                    spanBands: hullRingSpanBands,
                  ),
              ]),
      );
      await _publish(kGhostClusterHullSource, () {
        final ghostHullFeatures = [
          for (final c in scene.ghostClusters)
            if (c.hull.isNotEmpty)
              clusterHullFeature(
                c,
                outerColor: hullRingOuterColor,
                innerColor: hullRingInnerColor,
                spanBands: hullRingSpanBands,
              ),
        ];
        return ghostHullFeatures.isEmpty
            ? emptyFc()
            : featureCollection(ghostHullFeatures);
      });
      _appliedGhostClusters = scene.ghostClusters;
    }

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
