/// The camera moves a cluster drill owns: the two-stage capture/frame fit,
/// the pitch flatten and its restore, and the pan a large-detent focal change
/// asks for. Everything here is keyed on the director's drill scope, so a
/// panel pushed over a drill — or one drill replacing another — never reads
/// as a close.
library;

import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:map_patina/map_patina.dart' show FitBounds, FitCardBox;

import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/observability/camera_log.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import './clusters_provider.dart';
import './deferred_engine_write.dart';
import './drill_focal_provider.dart';
import './map_director_provider.dart';
import './map_scene_provider.dart';
import './ui/map_screen/drill_fit.dart';
import './ui/map_screen/shapes_binding.dart';
import './ui/map_screen/map_engine_host.dart';

/// Floor under the extent a drill's capture move frames to, so a tiny or
/// single-post cluster (extentMetres == 0) is framed as though it had this
/// spread rather than handing the fit a box with no span. Tunable.
const _kDrillCaptureFloorMetres = 3.0;

/// How long the drill's second, framing move eases over. Slower than the
/// screen's ordinary camera ease: it starts from rest once the capture has
/// landed, and should read as a settling adjustment rather than a second
/// jump. Tunable.
const _kDrillFrameEaseDuration = Duration(milliseconds: 450);

/// Whether opening a cluster drill eases the camera flat (pitch → 0) and
/// restores the pitch on close. Bearing is never touched either way — a drill
/// reframes, it does not re-aim.
///
/// On, because keeping the pitch needs fit work first: judged on device
/// 2026-08-16, a pitched drill at the middle detent puts the cluster wider
/// than the screen, since the pixel-radius fit assumes a top-down view and
/// its pitch term only compounds that. Turn this off once
/// the fit frames the real pitched ground quad — a drill that only pans and
/// zooms is the better behaviour, it just isn't usable yet.
const bool kDrillFlattensPitch = true;

/// What the drill's diagnostics record about the camera each fit is written
/// against: the content insets the engine is holding, and whether the camera
/// was at rest when the write went out.
typedef DrillCameraState = ({EdgeInsets insets, bool settled});

class DrillChoreographer {
  /// Takes the engine, the screen's `ref` and `context`, the screen's
  /// ordinary camera ease (so a drill's moves read like its browse moves),
  /// and a reader for the camera driver's live state — diagnostics only, so
  /// the two stay one-directional in every other respect.
  DrillChoreographer(
    this._engine,
    this._ref,
    this._context,
    this._cameraEase,
    this._cameraState,
  );

  final MapEngineHandle _engine;
  final WidgetRef _ref;

  /// The map screen's own context, for the viewport metrics every fit is
  /// solved against. Held rather than passed per call: it outlives every
  /// move here, exactly as the screen state that owns this does.
  final BuildContext _context;

  final Duration _cameraEase;
  final DrillCameraState Function() _cameraState;

  /// Whether `clustersProvider` currently holds the open drill's *own*
  /// clusters, not the level it was opened from — needed because
  /// `ClustersNotifier.build` returns its last-good list while the worker
  /// recomputes. Cleared on open/close, set when the worker's reply lands.
  bool _clustersLanded = false;

  /// Pitch held while a drill is open, restored on close — see
  /// [kDrillFlattensPitch]. Null whenever no drill is open.
  double? _preDrillPitch;

  ({String stage, double lat, double lng, double zoom})? _lastFitRequest;

  final _subscriptions = <ProviderSubscription<Object?>>[];

  // Gate on every deferred camera move below: a screen torn down between the
  // listener firing and the frame ending must not reach the engine or _ref.
  bool _disposed = false;

  /// Diagnostic only — the pose [_applyDrillFit] last solved and wrote, and
  /// which of the drill's two stages produced it. The camera driver reads
  /// this to log a settle's delta from what was asked for. Cleared when the
  /// drill closes. Nothing else may read this.
  ({String stage, double lat, double lng, double zoom})? get lastFitRequest =>
      _lastFitRequest;

  /// The drill's own reactions, registered once from the map screen's
  /// `initState` and ahead of the panel-geometry listener that reframes
  /// against the scope they resolve. Paired with [dispose].
  void registerListeners() {
    // A drill opening or closing invalidates whatever clusters are in hand:
    // until the worker answers, `clustersProvider` still holds the level being
    // left. Cleared here so the capture move runs off the tapped cluster and
    // nothing frames the wrong level.
    final scopeSubscription = _ref.listenManual(
      mapDirectorProvider.select((d) => d.drillScope),
      (prev, next) {
        cameraLog.recordDrillTrigScope(
          prevSeedId: prev?.leaderId,
          nextSeedId: next?.leaderId,
          landed: _clustersLanded,
        );
        _clustersLanded = false;
        _lastFitRequest = null;
      },
    );

    // The drill's second move: its sub-clusters arriving from the worker is
    // the first moment their hulls and cards can be framed exactly. Guarded on
    // the drill still being open — a reply can land late (measured at up to
    // 654ms on a Pixel 3), and a late one must not re-frame a drill the user
    // has already left.
    final clustersSubscription = _ref.listenManual(clustersProvider, (_, next) {
      final drillScope = _ref.read(mapDirectorProvider).drillScope;
      cameraLog.recordDrillTrigClusters(
        clusterCount: next.length,
        hasDrillScope: drillScope != null,
        landed: _clustersLanded,
        settled: _cameraState().settled,
      );
      if (drillScope == null) return;
      _clustersLanded = true;
      // Re-read at the frame's end rather than trusting the check above: the
      // deferral widens the window this guard already exists for.
      _deferCameraMove(() {
        if (_ref.read(mapDirectorProvider).drillScope == null) return;
        _frameDrillClusters();
      });
    });

    // A drill reframes the camera (position/zoom, via the driver's reframe)
    // but never re-aims it: bearing is untouched in both directions, and pitch
    // only if kDrillFlattensPitch. Keyed on drillScope rather than the top
    // panel entry, so a post detail pushed over a drill — or one drill
    // replacing another — is not mistaken for a close.
    final pitchSubscription = _ref.listenManual(
      mapDirectorProvider.select((d) => d.drillScope != null),
      (wasDrilled, isDrilled) {
        if (!kDrillFlattensPitch || wasDrilled == isDrilled) return;
        // The pitch to restore is read here, not at the frame's end: it is
        // the tilt the camera was resting at when the drill opened, and the
        // flatten this schedules is about to delete it.
        if (isDrilled) {
          _preDrillPitch = _engine.pose?.pitch;
          _deferCameraMove(
            () => _engine.setCamera(pitch: 0, ease: _cameraEase),
          );
        } else {
          final pitch = _preDrillPitch;
          _preDrillPitch = null;
          if (pitch != null) {
            _deferCameraMove(
              () => _engine.setCamera(pitch: pitch, ease: _cameraEase),
            );
          }
        }
      },
    );

    // Large-detent drill focal pan (see [_panToFocalCluster]); medium never
    // reacts here — its own fit already frames everything.
    final focalSubscription = _ref.listenManual(focalClusterIdProvider, (
      prev,
      next,
    ) {
      if (next == null || next == prev) return;
      if (_ref.read(panelDetentProvider) != PanelDetent.large) return;
      _deferCameraMove(_panToFocalCluster);
    });

    _subscriptions.addAll([
      scopeSubscription,
      clustersSubscription,
      pitchSubscription,
      focalSubscription,
    ]);
  }

  void dispose() {
    _disposed = true;
    for (final subscription in _subscriptions) {
      subscription.close();
    }
  }

  /// Sends one of this object's camera moves out at the end of the frame
  /// instead of inside the listener that asked for it. Every listener
  /// registered above runs inside the refresh pass that notified it, and the
  /// live engine answers a camera write with a pose in the same call — whose
  /// handlers write providers that pass has already rebuilt (see
  /// [writeOutsideRefreshPass]).
  void _deferCameraMove(VoidCallback move) =>
      writeOutsideRefreshPass(move, alive: () => !_disposed);

  /// Frames the drill at ([lat], [lng]) covering [extentMetres] for the
  /// detent the sheet just landed on. A drill never fits at
  /// [PanelDetent.large] — only pans (see [_panToFocalCluster]); any other
  /// detent frames in two moves (see [_captureDrillFrame]).
  void reframe({
    required PanelDetent detent,
    required double lat,
    required double lng,
    required double extentMetres,
  }) {
    if (detent == PanelDetent.large) {
      _panToFocalCluster();
      return;
    }

    // Once the drill's own clusters have landed, re-framing means framing
    // them. Before that, `clustersProvider` still holds the level being
    // drilled *out* of (`build` returns its last good list on a miss), which
    // is why this reads an explicit flag rather than the list itself.
    if (_clustersLanded) {
      _frameDrillClusters();
      return;
    }
    _captureDrillFrame(lat: lat, lng: lng, extentMetres: extentMetres);
  }

  /// Eases to [focalClusterIdProvider]'s current cluster centroid,
  /// lat/lng only. A no-op with no rested focal cluster, or one no longer
  /// in [clustersProvider].
  void _panToFocalCluster() {
    final clusterId = _ref.read(focalClusterIdProvider);
    if (clusterId == null) return;
    final cluster = _ref
        .read(clustersProvider)
        .where((c) => c.leader.id == clusterId)
        .firstOrNull;
    if (cluster == null) return;
    _engine.setCamera(
      lng: cluster.centroid.lng,
      lat: cluster.centroid.lat,
      ease: _cameraEase,
    );
  }

  /// The fixed insets a drill fit always solves against — medium's own,
  /// regardless of the detent actually applied (large's own insets would
  /// zoom out past what medium already framed).
  EdgeInsets _drillFitInsets() {
    final fraction = _ref
        .read(panelUxPolicyProvider)
        .fractionFor(PanelDetent.medium);
    return EdgeInsets.only(
      top: MediaQuery.of(_context).padding.top,
      bottom: MediaQuery.of(_context).size.height * fraction,
    );
  }

  /// The drill's first move: frames a box of [extentMetres] around the focal
  /// point with stand-in cards, since the real sub-clusters haven't come
  /// back from the cluster worker yet. [_frameDrillClusters] tightens the
  /// frame in afterwards rather than backing out from something too tight.
  void _captureDrillFrame({
    required double lat,
    required double lng,
    required double extentMetres,
  }) {
    if (!_engine.isLive) return;
    final stopwatch = markerProfiler.running ? (Stopwatch()..start()) : null;
    final bounds = _boundsAround(
      lat: lat,
      lng: lng,
      metres: max(extentMetres, _kDrillCaptureFloorMetres),
    );
    _applyDrillFit(
      stage: 'capture',
      bounds: bounds,
      cards: drillCaptureCards(bounds),
      ease: _cameraEase,
    );
    if (stopwatch != null) {
      markerProfiler.recordSpan(
        SpanName.drillChoreo,
        stopwatch.elapsedMicroseconds / 1000,
      );
    }
  }

  /// The drill's second move: frames its sub-clusters exactly, marker cards
  /// included. Writes immediately, even mid-flight — the animator's retarget
  /// carries the in-flight track's own velocity into the new one, so the
  /// join reads as continuous motion rather than a stall-and-relaunch.
  void _frameDrillClusters() {
    if (!_engine.isLive) return;

    final clusters = _ref.read(clustersProvider);
    if (clusters.isEmpty) return;
    final stopwatch = markerProfiler.running ? (Stopwatch()..start()) : null;
    // Live shapes only. `shapePushesFor` also returns the ghost stack — the
    // level being drilled out of — which would put the whole parent level in
    // the box and frame every drill identically.
    final pushes = shapePushesFor(_ref.read(mapSceneProvider));
    final bounds = drillFitBounds(
      shapes: [
        for (final push in pushes)
          if (!push.isGhost) push.shape,
      ],
      clusters: clusters,
    );
    if (bounds == null) return;
    _applyDrillFit(
      stage: 'frame',
      bounds: bounds,
      cards: drillFitCards(clusters),
      ease: _kDrillFrameEaseDuration,
      hullCounts: (
        live: pushes.where((p) => !p.isGhost).length,
        ghost: pushes.where((p) => p.isGhost).length,
      ),
    );
    if (stopwatch != null) {
      markerProfiler.recordSpan(
        SpanName.drillChoreo,
        stopwatch.elapsedMicroseconds / 1000,
      );
    }
  }

  /// Solves and applies one of the drill's two moves, recording what it
  /// asked for and what came back to [cameraLog].
  ///
  /// The record is here rather than at the call sites because a fit that
  /// returns null and a camera write the engine drops are both silent
  /// otherwise, and they look identical on device: the camera simply
  /// doesn't move.
  void _applyDrillFit({
    required String stage,
    required FitBounds bounds,
    required List<FitCardBox> cards,
    required Duration ease,
    ({int live, int ghost})? hullCounts,
  }) {
    final fit = _engine.cameraToFit(
      bounds: bounds,
      cards: cards,
      padding: kDrillPaddingPx,
      insets: _drillFitInsets(),
      // The drill eases pitch to 0 alongside this write, so the fit must be
      // told the pitch it is moving to — reading the in-flight one would
      // solve against a tilt that is being deleted as it computes.
      pitch: 0,
    );
    int? status;
    if (fit != null) {
      status = _engine.setCamera(
        lng: fit.lng,
        lat: fit.lat,
        zoom: fit.zoom,
        ease: ease,
      );
      _lastFitRequest = (
        stage: stage,
        lat: fit.lat,
        lng: fit.lng,
        zoom: fit.zoom,
      );
    }
    final camera = _cameraState();
    cameraLog.recordDrillFit(
      stage: stage,
      minLng: bounds.minLng,
      minLat: bounds.minLat,
      maxLng: bounds.maxLng,
      maxLat: bounds.maxLat,
      cardCount: cards.length,
      liveHulls: hullCounts?.live,
      ghostHulls: hullCounts?.ghost,
      insetTop: camera.insets.top,
      insetRight: camera.insets.right,
      insetBottom: camera.insets.bottom,
      insetLeft: camera.insets.left,
      settled: camera.settled,
      fitLat: fit?.lat,
      fitLng: fit?.lng,
      fitZoom: fit?.zoom,
      status: status,
    );
  }

  /// A square lng/lat box of [metres] half-width around a point. Longitude
  /// degrees shorten with latitude, so the two axes take different deltas.
  FitBounds _boundsAround({
    required double lat,
    required double lng,
    required double metres,
  }) {
    const metresPerLatDegree = 111320.0;
    final dLat = metres / metresPerLatDegree;
    final cosLat = cos(lat * pi / 180).abs();
    final dLng = cosLat < 1e-6 ? dLat : dLat / cosLat;
    return FitBounds(
      minLng: lng - dLng,
      minLat: lat - dLat,
      maxLng: lng + dLng,
      maxLat: lat + dLat,
    );
  }
}
