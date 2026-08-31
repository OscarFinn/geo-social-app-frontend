import 'dart:ui' show Rect, Size;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/frame_solver.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/engines/map_render/priority_window.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/core/observability/reload_probe.dart';
import './camera_live_provider.dart';
import './camera_settled_provider.dart';
import './camera_viewport_provider.dart';
import './clusters_provider.dart';
import './ui/camera_control_glyphs.dart' show kPitchGlyphMaxTiltDegrees;
import './ui/marker/marker_style.dart';

/// The current preview selection (see [selectPreviewSeeds]), re-derived from
/// [clustersProvider] and [cameraLiveProvider] (candidacy quad and pose —
/// [cameraViewportProvider] only until the first camera write publishes a
/// quad). The camera source publishes during a move as well as on settle, so
/// which markers exist tracks a camera still in flight. Owns the stickiness
/// memory [selectPreviewSeeds] needs across reselections — each call's
/// selection feeds the next one as its incumbents — so this is the one place
/// both the marker overlay and the thumbnail fetch provider read, rather than
/// each keeping its own copy that could drift out of sync.
class ClusterPreviewSelectionNotifier extends Notifier<List<MarkerCluster>> {
  ClusterPreviewSelectionNotifier({
    this.budget = kDefaultPreviewBudget,
    this.stickinessMargin = kDefaultStickinessMargin,
    this.priorityWindow = const PriorityWindow(),
    this.candidacyQuadPaddingFactor = kDefaultCandidacyQuadPaddingFactor,
    this.candidacyQuadMaxTiltDegrees = kPitchGlyphMaxTiltDegrees,
  });

  final int budget;
  final int stickinessMargin;

  /// The screen-space zone a candidate's drawn frame is classified against
  /// (see [PriorityWindow]).
  final PriorityWindow priorityWindow;

  /// How far the view quad's near edge is scaled outward (about its own
  /// midpoint) before a candidate's centroid is tested against it — see
  /// [paddedCandidacyQuad].
  final double candidacyQuadPaddingFactor;

  /// Tilt at which [paddedCandidacyQuad]'s far-edge pad has ramped fully
  /// back to a no-op — the camera's own hold-adjust pitch cap, so the pad
  /// finishes dying off exactly when the camera stops climbing.
  final double candidacyQuadMaxTiltDegrees;

  Set<String> _incumbents = const {};

  /// The list currently on offer. A reselection that lands on exactly the
  /// same clusters hands this same instance back: the camera moves far more
  /// often than the selection it implies changes, and Riverpod reads a fresh
  /// list of the same clusters as a change, waking every consumer down to the
  /// scene for nothing.
  List<MarkerCluster> _published = const [];

  @override
  List<MarkerCluster> build() {
    // The solve's own cost, for the per-tick-vs-threshold decision. Extra
    // work done purely to measure, so it is guarded here rather than inside
    // the probe.
    final measuring = reloadProbe.enabled || markerProfiler.running;
    final solveStopwatch = measuring ? (Stopwatch()..start()) : null;
    final previousIncumbents = markerProfiler.running
        ? _incumbents
        : const <String>{};
    final clusters = ref.watch(clustersProvider);
    final liveCamera = ref.watch(cameraLiveProvider);
    final cornerPairs = liveCamera.quad;
    final viewport = ref.watch(cameraViewportProvider);
    final pose = liveCamera.pose;
    // No camera write has published a view quad yet (startup, before the
    // first pose tick) — fall back to the padded lat/lng box so startup
    // candidacy is unchanged.
    final visible = cornerPairs != null
        ? partitionClustersByQuad(
            clusters,
            paddedCandidacyQuad(
              quadFromCornerPairs(cornerPairs),
              factor: candidacyQuadPaddingFactor,
              // No camera write has published a pose yet: no tilt reading
              // exists, so the far edge pads at the same full factor as the
              // near edge rather than guessing a ramp with no camera behind it.
              tiltDegrees: pose?.tiltDegrees ?? 0.0,
              maxTiltDegrees: candidacyQuadMaxTiltDegrees,
            ),
          ).inside
        : viewport == null
        ? clusters
        : cullClustersToBounds(clusters, viewport);

    // No camera write has published a pose yet (startup, before the first
    // pose tick) — every candidate ranks as inside, carries no screen
    // preference, and offers no rect for spacing to test.
    final geometry = pose == null || cornerPairs == null
        ? const <String, _CandidateGeometry>{}
        : _tiers(visible, pose, cornerPairs, priorityWindow);

    final selected = selectPreviewSeeds(
      clusters: visible,
      incumbents: _incumbents,
      tiers: {for (final e in geometry.entries) e.key: e.value.tier},
      geometry: {
        for (final e in geometry.entries)
          if (e.value.rect != null) e.key: e.value.rect!,
      },
      tiltDegrees: pose?.tiltDegrees,
      viewportHeight: pose?.viewportHeight,
      budget: budget,
      stickinessMargin: stickinessMargin,
    );
    _incumbents = {for (final c in selected) c.leader.id};
    // A cluster is immutable and has no value equality, so two lists holding
    // the same instances in the same order are the same selection.
    if (!listEquals(_published, selected)) _published = selected;
    if (solveStopwatch != null) {
      final solveMs = solveStopwatch.elapsedMicroseconds / 1000;
      reloadProbe.recordSelectionSolve(solveMs);
      if (markerProfiler.running) {
        markerProfiler.recordReselect(
          solveMs: solveMs,
          added: _incumbents.difference(previousIncumbents).length,
          removed: previousIncumbents.difference(_incumbents).length,
        );
        markerProfiler.recordOccupancy(used: selected.length, cap: budget);
      }
    }
    return _published;
  }
}

/// One candidate's screen classification and drawn frame rect (null past
/// the horizon) — [_tierFor]'s solve, computed once and split at the call
/// site into [selectPreviewSeeds]'s separate `tiers` and `geometry` inputs.
typedef _CandidateGeometry = ({WindowTier tier, Rect? rect});

/// Classifies every candidate's drawn frame against [window] and keeps the
/// frame's rect alongside it, keyed by seed id.
Map<String, _CandidateGeometry> _tiers(
  List<MarkerCluster> clusters,
  SettledCameraPose pose,
  List<CornerPair> cornerPairs,
  PriorityWindow window,
) {
  final solver = GroundToScreen.fromPairs(cornerPairs);
  // A degenerate quad (e.g. a corner-capture race at a mid-resize tick)
  // fits nothing -- every candidate falls back to the outside tier rather
  // than the selection solve crashing over it.
  if (solver == null) {
    return {
      for (final cluster in clusters)
        cluster.leader.id: (tier: WindowTier.outside, rect: null),
    };
  }
  final screenSize = Size(pose.viewportWidth, pose.viewportHeight);
  return {
    for (final cluster in clusters)
      cluster.leader.id: _tierFor(cluster, solver, window, screenSize),
  };
}

/// A candidate's frame size is fixed by its post type alone
/// (`ui/map_screen/marker_group.dart` classifies connectors the same way),
/// so a tier — and the rect it's classified from — is known before any
/// thumbnail or composed bitmap resolves.
_CandidateGeometry _tierFor(
  MarkerCluster cluster,
  GroundToScreen solver,
  PriorityWindow window,
  Size screenSize,
) {
  final frameSize = cluster.leader.postType != PostType.textOnly
      ? kMarkerStyle.photoSize
      : kMarkerStyle.textSize;
  final frame = solveFrameGeometry(
    solver: solver,
    centroidLat: cluster.centroid.lat,
    centroidLng: cluster.centroid.lng,
    frameSize: frameSize,
    cardFloatPx: kMarkerStyle.cardFloatPx,
  );
  // Past the horizon has no meaningful screen rect — furthest possible from
  // earning priority, so it ranks with the fully-outside tier and offers
  // spacing nothing to test.
  if (frame == null) return (tier: WindowTier.outside, rect: null);
  return (tier: window.classify(frame.rect, screenSize).tier, rect: frame.rect);
}

final clusterPreviewSelectionProvider =
    NotifierProvider<ClusterPreviewSelectionNotifier, List<MarkerCluster>>(
      ClusterPreviewSelectionNotifier.new,
      name: 'clusterPreviewSelection',
    );
