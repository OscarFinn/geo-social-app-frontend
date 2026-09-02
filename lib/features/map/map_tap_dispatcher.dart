/// Resolves a map tap against what was drawn and dispatches on what it hit —
/// the whole path between the screen's two gesture entries and the panel
/// stack.
library;

import 'dart:typed_data' show Float64List;
import 'dart:ui' show Offset, VoidCallback;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/observability/camera_log.dart';
import 'package:geo_social/core/utils/geo_utils.dart';
import '../posts/create_post_provider.dart';
import './clusters_provider.dart';
import './drill_focal_provider.dart';
import './drill_ghosts_provider.dart';
import './map_focus_provider.dart';
import './map_scene_provider.dart';
import './ui/map_screen/shapes_binding.dart';
import './ui/map_screen/map_engine_host.dart';
import './ui/map_screen/map_hit_test.dart';
import './ui/map_screen/marker_overlay.dart' show MarkerCardRegistry;

/// Radius in metres from [c]'s centroid to its farthest member, which is what
/// a drill fits the camera to. [MarkerCluster.hull] is always convexHull's
/// raw output (never empty — every cell has >= 1 member), and the farthest
/// member from any point is always a hull vertex, so looping over it against
/// [MarkerCluster.centroid] is exact whatever the vertex count — true real-
/// coordinate geometry, never the display-inflated ring `shapes_binding.dart`
/// draws.
double cellFitExtentMetres(MarkerCluster c) {
  var maxMetres = 0.0;
  for (final v in c.hull) {
    final d = distanceMetres(c.centroid.lat, c.centroid.lng, v.lat, v.lng);
    if (d > maxMetres) maxMetres = d;
  }
  return maxMetres;
}

/// Everything drilling into [cluster] needs — member ids plus its stored
/// sub-layer — from whichever serve it came from (live list, ghost level,
/// or the cluster itself). Also pre-stages the drill's first paint.
({
  List<String> memberIds,
  List<String> subSiteIds,
  List<double> subClaimSpreads,
  double subRadiusMetres,
})
clusterDrillPayload(WidgetRef ref, MarkerCluster cluster) {
  final clusters = ref.read(clustersProvider.notifier);
  final located =
      clusters.locate(cluster) ??
      ref.read(drillGhostsProvider.notifier).locate(cluster);
  if (located == null) {
    return (
      memberIds: cluster.memberIds,
      subSiteIds: const [],
      subClaimSpreads: const [],
      subRadiusMetres: 0,
    );
  }
  final sub = clusters.subLayerIn(located.rows, located.index);
  final memberIds = clusters.memberIdsIn(located.rows, located.index);
  clusters.prepareDrill(located.rows, located.index, cluster, memberIds);
  return (
    memberIds: memberIds,
    subSiteIds: sub.siteIds,
    subClaimSpreads: sub.claimSpreads,
    subRadiusMetres: sub.radiusMetres,
  );
}

class MapTapDispatcher {
  /// [_onBareMapTap] is the screen's own bare-map policy, the one branch that
  /// isn't this class's to decide (placement return, detent yield, drill out).
  MapTapDispatcher(
    this._engine,
    this._ref,
    this._markerCards,
    this._shapes,
    this._onBareMapTap,
  );

  final MapEngineHandle _engine;
  final WidgetRef _ref;
  final MarkerCardRegistry _markerCards;
  final ShapesBinding _shapes;
  final VoidCallback _onBareMapTap;

  /// Resolves [localPosition] against the painted card rects and then the
  /// live/ghost cluster sets, and dispatches on the hit kind — one entry
  /// point for every tap regardless of source (see the map screen's
  /// gesture-lock wrapper for why there are two callers). A no-op with no
  /// live engine or pose yet ([_resolveHit] returns null) — nothing is on
  /// screen to have been tapped.
  void onTap(Offset localPosition) {
    final hit = _resolveHit(localPosition);
    if (hit == null) return;
    // Content isn't rendered while the create-post surface is active, so a
    // stale geometric hit must be swallowed on every content branch. Bare
    // map is exempt: it has its own placement policy.
    switch (hit) {
      case MarkerCardHit(:final cluster, :final postId):
        if (_ref.read(composeProvider).active) return;
        _dispatchMarkerCardHit(cluster, postId);
      case LiveClusterHit(:final cluster):
        if (_ref.read(composeProvider).active) return;
        _dispatchLiveClusterHit(cluster);
      case GhostClusterHit(:final cluster):
        if (_ref.read(composeProvider).active) return;
        _dispatchGhostClusterHit(cluster);
      case NoMapHit():
        // kFarLayer has no hit-test branch — a tap on a far cell falls
        // through to bare-map, matching today's behaviour (the layer has
        // never had a dispatch branch). A future far-cell tap-reveal must
        // apply the same inside-500m mask the scene already renders under
        // (map_scene_provider.dart's farBeyondDisc/kNearRadius), or a masked
        // (unrendered) cell would answer a tap nothing was actually drawn at.
        _onBareMapTap();
    }
  }

  /// Card frames first, then ground: a card's own rect claims the tap over
  /// anything beneath it, including the shape it floats above. Cards are
  /// tested in screen space against [MarkerCardRegistry.painted], the rects
  /// last painted; only if none contains the tap is [localPosition]
  /// unprojected to ground coordinates for [hitTestMapTap] against
  /// [ShapesBinding.lastPush]'s shapes. Drawn geometry is the hit geometry
  /// on both paths, so neither re-derives a shape.
  ///
  /// A card whose cluster is no longer live — a leaving card still fading —
  /// falls through to the ground test rather than swallowing the tap.
  MapTapHit? _resolveHit(Offset localPosition) {
    final card = hitTestMarkerCards(
      localPosition: localPosition,
      painted: _markerCards.painted,
    );
    if (card != null) {
      final cluster = _liveClusterFor(card.clusterId);
      if (cluster != null) {
        return MarkerCardHit(cluster: cluster, postId: card.postId);
      }
    }

    final unprojected = _engine.unprojectPoints(
      Float64List.fromList([localPosition.dx, localPosition.dy]),
    );
    if (unprojected == null || unprojected.isEmpty) return null;

    return hitTestMapTap(
      tapLat: unprojected[1],
      tapLng: unprojected[0],
      pushed: _shapes.lastPush,
    );
  }

  /// The live cluster [leaderId] names in the scene the markers were minted
  /// from, or null when it has since gone.
  MarkerCluster? _liveClusterFor(String leaderId) {
    for (final cluster in _ref.read(mapSceneProvider).clusters) {
      if (cluster.leader.id == leaderId) return cluster;
    }
    return null;
  }

  /// Records the tap in the camera log and builds [cluster]'s drill entry
  /// against the user's current position — null when no fix has arrived, the
  /// one condition under which a cluster tap does nothing at all.
  ClusterEntry? _drillEntryFor(MarkerCluster cluster, {required String kind}) {
    final pose = _engine.pose;
    cameraLog.recordDrillTap(
      kind: kind,
      leaderId: cluster.leader.id,
      memberCount: cluster.count,
      poseLat: pose?.lat,
      poseLng: pose?.lng,
      poseZoom: pose?.zoom,
      poseBearing: pose?.bearing,
      posePitch: pose?.pitch,
    );
    final pos = _ref.read(locationProvider).value;
    if (pos == null) return null;
    final payload = clusterDrillPayload(_ref, cluster);
    return ClusterEntry(
      leaderId: cluster.leader.id,
      memberIds: payload.memberIds,
      lat: pos.latitude,
      lng: pos.longitude,
      leaderLat: cluster.leader.lat,
      leaderLng: cluster.leader.lng,
      centroidLat: cluster.centroid.lat,
      centroidLng: cluster.centroid.lng,
      extentMetres: cellFitExtentMetres(cluster),
      subSiteIds: payload.subSiteIds,
      subClaimSpreads: payload.subClaimSpreads,
      subRadiusMetres: payload.subRadiusMetres,
    );
  }

  void _dispatchLiveClusterHit(MarkerCluster cluster) {
    final entry = _drillEntryFor(cluster, kind: 'live');
    if (entry == null) return;
    pushDrillEntry(entry);
  }

  /// A card tap opens the post that card was previewing, with its cluster's
  /// list beneath it, so back lands on the list whatever the cluster's size.
  ///
  /// [postId] is the id the card painted under. The post's own pin and photo
  /// flag come from [clusterDisplayPostsProvider] — the state that chose that
  /// preview in the first place — and fall back to the cluster's seed when it
  /// has moved on to a different post since the card was drawn.
  void _dispatchMarkerCardHit(MarkerCluster cluster, String postId) {
    final entry = _drillEntryFor(cluster, kind: 'card');
    if (entry == null) return;
    pushDrillEntry(entry);
    final preview = _ref.read(clusterDisplayPostsProvider)[cluster.leader.id];
    final post = preview != null && preview.id == postId ? preview : null;
    _ref
        .read(panelStackProvider.notifier)
        .push(
          PostDetailEntry(
            postId: postId,
            siblingIds: entry.memberIds,
            lat: post?.lat ?? cluster.leader.lat,
            lng: post?.lng ?? cluster.leader.lng,
            hasPhoto: post != null
                ? post.image != null
                : cluster.leader.imageKey != null,
          ),
        );
  }

  void _dispatchGhostClusterHit(MarkerCluster ghost) {
    final entry = _drillEntryFor(ghost, kind: 'ghost');
    if (entry == null) return;
    transferDrillRoot(entry);
  }

  /// Captures the ghost level and pushes [entry] as one unit, capture first —
  /// see [DrillGhostsNotifier] for why the capture can't be reactive. Repeats
  /// [PanelStackNotifier.push]'s re-push guard up front: a subdivision cluster
  /// often carries the drilled seed's own id, so re-tapping it would no-op the
  /// push while the capture still landed, leaving a ghost level with no owning
  /// [ClusterEntry] that the count-based shrink can't reconcile.
  void pushDrillEntry(ClusterEntry entry) {
    final stack = _ref.read(panelStackProvider);
    if (stack.isNotEmpty && stack.last == entry) return;
    final clusters = _ref.read(clustersProvider.notifier);
    _ref
        .read(drillGhostsProvider.notifier)
        .pushLevel(
          _ref.read(clustersProvider),
          excludingSeedId: entry.leaderId,
          renderedRows: clusters.served,
        );
    _ref.read(panelStackProvider.notifier).push(entry);
  }

  /// Ghost-tap drill-root transfer: retargets the ghost stack, then swaps the
  /// panel stack's drill root, in [pushDrillEntry]'s capture-then-mutate
  /// order. Repeats [PanelStackNotifier.replaceDrillRoot]'s decline guard up
  /// front, since a replacement declining after the retarget ran would desync
  /// the exclusion from the actual root. Pans the camera itself:
  /// replaceDrillRoot leaves stack length unchanged, so the screen's
  /// length-keyed focus listener never fires for it.
  void transferDrillRoot(ClusterEntry entry) {
    final stack = _ref.read(panelStackProvider);
    final rootIndex = stack.lastIndexWhere((e) => e is ClusterEntry);
    if (rootIndex == -1 || stack[rootIndex] == entry) return;
    _ref.read(drillGhostsProvider.notifier).retarget(entry.leaderId);
    _ref.read(panelStackProvider.notifier).replaceDrillRoot(entry);
    _ref
        .read(mapFocusProvider.notifier)
        .centreOnPosition(
          entry.centroidLat ?? entry.leaderLat,
          entry.centroidLng ?? entry.leaderLng,
          extentMetres: entry.extentMetres,
        );
  }
}
