/// The production [GeoJsonSink] adapter over the maplibre controller, and
/// the test seam that drives a live [MapScreen] without native hit-testing.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/map_render/map_scene_renderer.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import '../../clusters_provider.dart';
import '../../drill_ghosts_provider.dart';
import '../../map_sort_provider.dart';
import '../../top_cluster.dart';
import '../map_screen.dart' show cellFitExtentMetres;

// ── Production GeoJsonSink adapter ────────────────────────────────────────────

class ControllerGeoJsonSink implements GeoJsonSink {
  ControllerGeoJsonSink(this._controller);
  final MapLibreMapController _controller;

  @override
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc) async {
    if (!settleProfiler.enabled) {
      return _controller.setGeoJsonSource(sourceId, fc);
    }
    // The plugin's own `setGeoJsonSource` re-encodes `fc` internally rather
    // than taking pre-encoded bytes (see `method_channel_maplibre_gl.dart`),
    // so there's no way to read its real encode cost apart from the channel
    // call it's fused into — this is a second, measurement-only pass over
    // the same data, timed on its own so it's not mistaken for free.
    final encodeStopwatch = Stopwatch()..start();
    final encoded = utf8.encode(jsonEncode(fc));
    encodeStopwatch.stop();
    final channelStopwatch = Stopwatch()..start();
    await _controller.setGeoJsonSource(sourceId, fc);
    channelStopwatch.stop();
    settleProfiler.recordSourcePublish(
      sourceId: sourceId,
      encodeMs: encodeStopwatch.elapsedMicroseconds / 1000,
      channelAwaitMs: channelStopwatch.elapsedMicroseconds / 1000,
      bytes: encoded.length,
      featureCount: (fc['features'] as List).length,
    );
  }

  @override
  Future<void> addImage(String name, Uint8List bytes) =>
      _controller.addImage(name, bytes);
}

// ── Test seam ─────────────────────────────────────────────────────────────

/// Drives a live [MapScreen] the way a user's taps would, bypassing native-
/// map hit-testing (see [MapScreen.onTestHooksReady]). Takes [_pushDrillEntry]
/// and [_transferDrillRoot] as closures rather than the owning state object,
/// so this public class never has to name that state's private type.
@visibleForTesting
class MapScreenTestHooks {
  MapScreenTestHooks(
    this._ref,
    this._pushDrillEntry,
    this._transferDrillRoot,
    this._settleToMedium,
  );

  final WidgetRef _ref;
  final void Function(ClusterEntry entry) _pushDrillEntry;
  final void Function(ClusterEntry entry) _transferDrillRoot;
  final Future<void> Function() _settleToMedium;

  /// Seed ids of a rank spread of drillable clusters (see
  /// [rankSpreadClusters]), highest-ranked first, so one harness run covers
  /// shape quality from clean at top rank to gerrymandered at low rank.
  List<String> rankSpreadSeedIds() => [
    for (final c in rankSpreadClusters(_ref.read(clustersProvider))) c.seed.id,
  ];

  /// Drills into the highest-ranked cluster under the live sort.
  Future<void> drillIntoTopCluster() async {
    final top = topRankedCluster(
      _ref.read(clustersProvider),
      _ref.read(mapSortProvider),
    );
    if (top != null) await drillIntoCluster(top.seed.id);
  }

  /// Drills into the cluster seeded by [seedId] exactly as a real tap on it
  /// would (mirrors [_MapScreenState._onFeatureTapped]'s [kClustersLayer]
  /// branch, including the single-member lone-post push), then awaits the
  /// subdivision landing. No-op if no live cluster carries [seedId].
  Future<void> drillIntoCluster(String seedId) async {
    final target = _ref
        .read(clustersProvider)
        .where((c) => c.seed.id == seedId)
        .firstOrNull;
    final pos = _ref.read(locationProvider).value;
    if (target == null || pos == null) return;
    _pushDrillEntry(
      ClusterEntry(
        seedId: target.seed.id,
        memberIds: target.memberIds,
        lat: pos.latitude,
        lng: pos.longitude,
        seedLat: target.seed.lat,
        seedLng: target.seed.lng,
        centroidLat: target.centroid.lat,
        centroidLng: target.centroid.lng,
        extentMetres: cellFitExtentMetres(target),
      ),
    );
    if (target.memberIds.length == 1) {
      _ref
          .read(panelStackProvider.notifier)
          .push(
            PostDetailEntry(
              postId: target.memberIds.single,
              siblingIds: target.memberIds,
              lat: target.seed.lat,
              lng: target.seed.lng,
              hasPhoto: target.seed.imageKey != null,
            ),
          );
    }
    await _ref.read(clustersProvider.notifier).whenSettled();
  }

  /// Seed ids of the current top ghost level, in that level's order; empty
  /// if no drill is open.
  List<String> currentGhostSeedIds() {
    final levels = _ref.read(drillGhostsProvider);
    if (levels.isEmpty) return const [];
    return [for (final c in levels.last.clusters) c.seed.id];
  }

  /// Transfers the drill root to the top-level ghost seeded by [seedId],
  /// exactly as a real ghost tap would (mirrors
  /// [_MapScreenState._onFeatureTapped]'s [kGhostClustersLayer] branch),
  /// then awaits the subdivision landing. No-op if [seedId] isn't in the
  /// current top ghost level.
  Future<void> transferToGhost(String seedId) async {
    final levels = _ref.read(drillGhostsProvider);
    if (levels.isEmpty) return;
    final ghost = levels.last.clusters
        .where((c) => c.seed.id == seedId)
        .firstOrNull;
    final pos = _ref.read(locationProvider).value;
    if (ghost == null || pos == null) return;
    _transferDrillRoot(
      ClusterEntry(
        seedId: ghost.seed.id,
        memberIds: ghost.memberIds,
        lat: pos.latitude,
        lng: pos.longitude,
        seedLat: ghost.seed.lat,
        seedLng: ghost.seed.lng,
        centroidLat: ghost.centroid.lat,
        centroidLng: ghost.centroid.lng,
        extentMetres: cellFitExtentMetres(ghost),
      ),
    );
    await _ref.read(clustersProvider.notifier).whenSettled();
  }

  /// Settles the open drill panel to its medium detent — the harness frames
  /// the drill scene here so more of the map (sub-clusters and ghosts) is
  /// visible above the sheet than at the default (large) opening detent.
  Future<void> settleToMedium() => _settleToMedium();
}
