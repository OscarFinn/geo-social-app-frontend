/// Test-only seam onto a live [MapScreen]: drives the camera and drill
/// actions the same way a user gesture would, without native hit-testing.
/// Constructed once by `_MapScreenState` and handed to
/// `MapScreen.onTestHooksReady` the first time `MapPatinaState` mounts.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:map_patina/map_patina.dart';

import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import '../../clusters_provider.dart';
import '../../map_fetch_provider.dart';
import '../../drill_ghosts_provider.dart';
import '../../map_tap_dispatcher.dart'
    show cellFitExtentMetres, clusterDrillPayload;
import '../../top_cluster.dart' show rankSpreadClusters;
import './map_engine_host.dart' show MapEngineHandle;

class MapScreenTestHooks {
  MapScreenTestHooks(
    this._ref,
    this._engine,
    this._pushDrillEntry,
    this._transferDrillRoot,
    this._settleToMedium,
  );

  final WidgetRef _ref;
  final MapEngineHandle _engine;
  final void Function(ClusterEntry entry) _pushDrillEntry;
  final void Function(ClusterEntry entry) _transferDrillRoot;
  final Future<void> Function() _settleToMedium;

  /// Forwards to [MapPatinaState.setCamera] on the mounted engine; a no-op
  /// (returns null) if called before the engine's first frame mounts it.
  int? setCamera({
    double? lat,
    double? lng,
    double? zoom,
    double? bearing,
    double? pitch,
    required Duration? ease,
  }) => _engine.setCamera(
    lat: lat,
    lng: lng,
    zoom: zoom,
    bearing: bearing,
    pitch: pitch,
    ease: ease,
  );

  /// Forwards to [MapPatinaState.fling] on the mounted engine, so a driven
  /// run can reproduce a fling's decay curve without synthesizing touches.
  /// Pan is screen px/s, bearing/pitch deg/s, zoom levels/s; every axis
  /// pivots at the viewport centre.
  int? fling({
    double panX = 0.0,
    double panY = 0.0,
    double bearing = 0.0,
    double zoom = 0.0,
    double pitch = 0.0,
  }) => _engine.fling(
    panX: panX,
    panY: panY,
    bearing: bearing,
    zoom: zoom,
    pitch: pitch,
  );

  /// The mounted engine's settle events -- null before [MapPatinaState]
  /// exists. Prefer [nextSettle] to await one event rather than polling this.
  ValueListenable<MapPose?>? get settledPose => _engine.settledPoseListenable;

  /// The mounted engine's current pose+ground-quad -- exactly what
  /// `marker_overlay.dart`'s live reprojection reads (see
  /// [MapEngineHandle.view]). Null before the engine's first tick.
  MapView? get view => _engine.view;

  /// Awaits the next settle after this call lands, so a pose-driving test
  /// step blocks on the engine actually arriving instead of sleeping a fixed
  /// duration. Throws [StateError] with no engine mounted yet, and
  /// [TimeoutException] if [timeout] elapses first.
  Future<MapPose> nextSettle({Duration timeout = const Duration(seconds: 15)}) {
    final settles = _engine.settledPoseListenable;
    if (settles == null) {
      throw StateError('MapScreenTestHooks.nextSettle: no engine mounted');
    }
    final completer = Completer<MapPose>();
    void onSettle() {
      final pose = settles.value;
      if (pose == null || completer.isCompleted) return;
      settles.removeListener(onSettle);
      completer.complete(pose);
    }

    settles.addListener(onSettle);
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        settles.removeListener(onSettle);
        throw TimeoutException(
          'MapScreenTestHooks.nextSettle: no settle within $timeout',
        );
      },
    );
  }

  /// Completes once the initial banded `/map` sweep has fully landed:
  /// [MapState.isLoading] false (first band painted) with no bands still
  /// outstanding ([MapState.isSweeping]). Poll-based -- the provider is
  /// plain Riverpod state with no completion stream to await.
  Future<void> waitForInitialMapLoad({
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final map = _ref.read(mapDataProvider);
      if (!map.isLoading && !map.isSweeping) return;
      if (DateTime.now().isAfter(deadline)) {
        throw TimeoutException(
          'MapScreenTestHooks.waitForInitialMapLoad: '
          'sweep not complete within $timeout',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  /// Seed ids of a rank spread of drillable clusters (see
  /// [rankSpreadClusters]), highest-ranked first, so one harness run covers
  /// shape quality from clean at top rank to gerrymandered at low rank.
  List<String> rankSpreadSeedIds() => [
    for (final c in rankSpreadClusters(_ref.read(clustersProvider)))
      c.leader.id,
  ];

  /// Drills into the cluster seeded by [leaderId] exactly as a real tap on it
  /// would (mirrors `map_hit_test.dart`'s `LiveClusterHit` dispatch,
  /// including the single-member lone-post push), then awaits the
  /// subdivision landing. No-op if no live cluster carries [leaderId].
  Future<void> drillIntoCluster(String leaderId) async {
    final target = _ref
        .read(clustersProvider)
        .where((c) => c.leader.id == leaderId)
        .firstOrNull;
    final pos = _ref.read(locationProvider).value;
    if (target == null || pos == null) return;
    final payload = clusterDrillPayload(_ref, target);
    final memberIds = payload.memberIds;
    _pushDrillEntry(
      ClusterEntry(
        leaderId: target.leader.id,
        memberIds: memberIds,
        lat: pos.latitude,
        lng: pos.longitude,
        leaderLat: target.leader.lat,
        leaderLng: target.leader.lng,
        centroidLat: target.centroid.lat,
        centroidLng: target.centroid.lng,
        extentMetres: cellFitExtentMetres(target),
        subSiteIds: payload.subSiteIds,
        subClaimSpreads: payload.subClaimSpreads,
        subRadiusMetres: payload.subRadiusMetres,
      ),
    );
    if (memberIds.length == 1) {
      _ref
          .read(panelStackProvider.notifier)
          .push(
            PostDetailEntry(
              postId: memberIds.single,
              siblingIds: memberIds,
              lat: target.leader.lat,
              lng: target.leader.lng,
              hasPhoto: target.leader.imageKey != null,
            ),
          );
    }
    await _ref.read(clustersProvider.notifier).whenSettled();
  }

  /// Transfers the drill root to the top-level ghost seeded by [leaderId],
  /// exactly as a real ghost tap would (mirrors `map_hit_test.dart`'s
  /// `GhostClusterHit` dispatch), then awaits the subdivision landing.
  /// No-op if [leaderId] isn't in the current top ghost level.
  Future<void> transferToGhost(String leaderId) async {
    final levels = _ref.read(drillGhostsProvider);
    if (levels.isEmpty) return;
    final ghost = levels.last.clusters
        .where((c) => c.leader.id == leaderId)
        .firstOrNull;
    final pos = _ref.read(locationProvider).value;
    if (ghost == null || pos == null) return;
    final payload = clusterDrillPayload(_ref, ghost);
    _transferDrillRoot(
      ClusterEntry(
        leaderId: ghost.leader.id,
        memberIds: payload.memberIds,
        lat: pos.latitude,
        lng: pos.longitude,
        leaderLat: ghost.leader.lat,
        leaderLng: ghost.leader.lng,
        centroidLat: ghost.centroid.lat,
        centroidLng: ghost.centroid.lng,
        extentMetres: cellFitExtentMetres(ghost),
        subSiteIds: payload.subSiteIds,
        subClaimSpreads: payload.subClaimSpreads,
        subRadiusMetres: payload.subRadiusMetres,
      ),
    );
    await _ref.read(clustersProvider.notifier).whenSettled();
  }

  /// Settles the open drill panel to its medium detent -- the harness frames
  /// the drill scene here so more of the map (sub-clusters and ghosts) is
  /// visible above the sheet than at the default (large) opening detent.
  Future<void> settleToMedium() => _settleToMedium();
}
