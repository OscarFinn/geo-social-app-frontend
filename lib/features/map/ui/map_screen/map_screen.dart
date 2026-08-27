import 'dart:async';
import 'dart:math';
import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:map_patina/map_patina.dart';
import 'package:path_provider/path_provider.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show CornerPair;
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/engines/mercator.dart'
    show mercatorXFraction, mercatorYFraction;
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/observability/camera_log.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_geometry_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/widgets/hold_adjust_engine.dart'
    show wrapDegrees;
import '../../../posts/create_post_provider.dart';
import '../../camera_pitch_stops.dart';
import '../../camera_viewport_provider.dart';
import '../../cluster_bin_provider.dart';
import '../../clusters_provider.dart';
import '../../drill_focal_provider.dart';
import '../../map_debug.dart';
import '../../map_debug_readout.dart';
import '../../camera_settled_provider.dart';
import '../../map_fetch_provider.dart';
import '../../map_scene_provider.dart';
import '../../map_director_provider.dart';
import '../../map_location_coordinator.dart';
import '../../map_tap_dispatcher.dart';
import '../camera_control_glyphs.dart';
import '../camera_controls_column.dart';
import '../filter_sheet.dart';
import './compose_marker_preview.dart';
import './compose_panel.dart';
import './drill_fit.dart';
import './hulls_binding.dart';
import './map_engine_handle.dart';
import './panel_sheet_host.dart';
import './patina_cells.dart';
import './pin_placement_surface.dart';
import './marker_overlay.dart';
import './marker_overlay_model.dart';
import './test_hooks.dart';

part 'camera.dart';

/// The attribution button's distance from the trailing map edge, logical px.
/// Bottom uses the FAB row's own margin instead (see its Positioned) so the
/// two sit on one line.
const _kAttributionRightMargin = 16.0;

/// The debug FABs' "on" background colour (capture frozen, markers hidden).
const kCaptureQuadColor = Color(0xFF00E5FF);

/// Floor under the extent a drill's capture move frames to, so a tiny or
/// single-post cluster (extentMetres == 0) is framed as though it had this
/// spread rather than handing the fit a box with no span. Tunable.
const _kDrillCaptureFloorMetres = 3.0;

/// How long the drill's second, framing move eases over. Slower than
/// [_kCameraEaseDuration]: it starts from rest once the capture has landed,
/// and should read as a settling adjustment rather than a second jump.
/// Tunable.
const _kDrillFrameEaseDuration = Duration(milliseconds: 450);

/// How far past the visible region the viewport cull's pad extends, as a
/// fraction of the region's own span. Covers how far the camera travels
/// between re-culls, so only a hard fling past the pad shows a momentary
/// edge. Tunable.
const kCullPadFraction = 0.25;

/// How far inside the last-written pad's edge, as a fraction of the pad's own
/// span, the cheap per-tick [approximateLiveBounds] estimate must stay before
/// a re-cull fires. Absorbs that estimate's error, which ignores
/// bearing/tilt. Tunable.
const kCullTriggerMarginFraction = 0.1;

/// Every non-hold camera write this screen makes eases over this duration.
/// Tunable.
const _kCameraEaseDuration = Duration(milliseconds: 300);

/// Whether opening a cluster drill eases the camera flat (pitch → 0) and
/// restores the pitch on close. Bearing is never touched either way — a drill
/// reframes, it does not re-aim.
///
/// On, because keeping the pitch needs fit work first: judged on device
/// 2026-08-16, a pitched drill at the middle detent puts the cluster wider
/// than the screen, since [_drillFitZoom]'s pixel-radius fit assumes a
/// top-down view and its pitch term only compounds that. Turn this off once
/// the fit frames the real pitched ground quad — a drill that only pans and
/// zooms is the better behaviour, it just isn't usable yet.
const bool kDrillFlattensPitch = true;

/// One [MapPatinaState.unprojectPoints] capture of the viewport's four screen
/// corners: the ground/screen pairs [CameraSettled.quad] publishes, and the
/// lat/lng bounding box the cull providers key on — both come from the same
/// unproject call, so they can never disagree about which settle produced
/// them.
typedef _CornerCapture = ({List<CornerPair> pairs, ViewportBounds bounds});

/// Number of poses a pitch tap cycles through. Tunable.
const _kPitchStopCount = 3;

/// Tilt is never shown as a number, so the poses are free to be the
/// perceptually even ones rather than round degrees. Deliberately unrelated
/// to the pitch rail's own even ruler (see `ui/camera_controls_column.dart`).
final _pitchStops = pitchStopsDegrees(
  count: _kPitchStopCount,
  maxTiltDegrees: kPitchGlyphMaxTiltDegrees,
);

// Injectable seam so tests can supply a fixed cache dir without touching
// path_provider's platform channel.
typedef CacheDirResolver = Future<String> Function();

/// Subdirectory name the engine's tile cache lives under, inside the
/// platform's application-cache directory (OS-clearable, unlike documents).
const _kMapCacheDirName = 'map_patina_tiles';

/// Default [CacheDirResolver]: the engine's own subdirectory under the
/// platform cache dir. Doesn't create it -- the native engine's own disk
/// cache does that itself on open (`std::fs::create_dir_all`), so this is a
/// pure path computation, no I/O beyond path_provider's own lookup.
Future<String> _defaultCacheDirResolver() async {
  final base = await getApplicationCacheDirectory();
  return '${base.path}/$_kMapCacheDirName';
}

/// The map's fresh-boot pose — London. Only ever applied to a truly
/// fresh first engine; a recreated engine resumes its own last pose instead
/// (see [MapPatinaState.initialPose]'s doc).
const _kInitialMapPose = MapPose(
  lng: -0.1278,
  lat: 51.5074,
  zoom: kInitialZoom,
  bearing: 0.0,
  pitch: 0.0,
);

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key, this.cacheDirResolver, this.onTestHooksReady});

  /// Test seam: overrides how the engine's tile cache directory is
  /// resolved, so a widget test never touches path_provider's platform
  /// channel. Null (production default) falls back to
  /// [_defaultCacheDirResolver].
  @visibleForTesting
  final CacheDirResolver? cacheDirResolver;

  /// Test seam: called once, the first time [MapPatinaState] mounts, with a
  /// [MapScreenTestHooks] bound to this screen's state -- lets an
  /// integration test drive the camera and drill actions without native
  /// hit-testing. Null (production default) never fires.
  @visibleForTesting
  final void Function(MapScreenTestHooks hooks)? onTestHooksReady;

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  /// Pushes each scene's clusters/ghosts to the engine's native hull
  /// surface (`setHulls`/`setHullStyles`).
  final _hullsBinding = HullsBinding();

  /// The marker card rects the overlay last painted — the card half of what
  /// [MapTapDispatcher] tests a tap against.
  final _markerCards = MarkerCardRegistry();

  /// Reaches the mounted [MapPatina]'s state — the camera write path
  /// ([MapPatinaState.setCamera]/[setInsets]) and the pose/settledPose
  /// listenables this screen's camera plumbing subscribes to (see
  /// `camera.dart`'s `_ensureMapPatinaListenersAttached`).
  final _mapPatinaKey = GlobalKey<MapPatinaState>();

  /// [_mapPatinaKey] as the collaborators below see it — they get the engine
  /// through this and never touch the key itself.
  late final _engine = MapEngineHandle(_mapPatinaKey);

  /// Location writes: the engine fix feed, centre-on-user, recentre, and the
  /// fresh fix pin placement opens against.
  late final _location = MapLocationCoordinator(
    _engine,
    ref,
    _kCameraEaseDuration,
  );

  /// Tap resolution and dispatch for both gesture entries (see
  /// [_onLockedMapTapUp] and [build]'s `MapPatina.onTap`).
  late final _tapDispatcher = MapTapDispatcher(
    _engine,
    ref,
    _markerCards,
    _hullsBinding,
    _onMapTap,
  );

  /// The create-post surface's seam: the FAB that opens a placement, the
  /// live caption the preview draws, and the settle gate the camera un-gates.
  final _placement = PinPlacementController();

  /// The panel sheet's seam: the two sheet moves driven from outside its
  /// host (a bare-map yield and the test hook's jump to medium).
  final _sheetHost = PanelSheetController();

  /// The marker overlay's content-cadence model — rebuilt only where the
  /// [mapSceneProvider] listener applies scene changes, never per frame.
  /// Starts empty so the first frame (before any scene has arrived) paints
  /// no dots.
  MarkerOverlayModel _markerOverlayModel = markerOverlayModelFor(
    MapScene.empty,
  );

  /// [MarkerOverlay]'s projections source before [MapPatina] has mounted
  /// (the async cacheDir resolution gates that, see build()) — always null,
  /// same content the overlay gets once a real engine exists but hasn't
  /// ticked yet. Swapped for the mounted [MapPatinaState]'s own listenable
  /// by [_ensureMarkerOverlayProjectionsAttached].
  final _noProjections = ValueNotifier<MarkerProjection?>(null);

  /// Guards [_ensureMarkerOverlayProjectionsAttached] so it forces the one
  /// rebuild that swaps [_noProjections] for the mounted [MapPatinaState]'s
  /// real projections listenable, exactly once per widget lifetime — same
  /// retry idiom as `camera.dart`'s `_ensureMapPatinaListenersAttached`.
  bool _markerOverlayProjectionsAttached = false;

  /// Guards [_ensureMapPatinaListenersAttached] so it wires up
  /// [MapPatinaState.pose]/[MapPatinaState.settledPose] exactly once per
  /// widget lifetime, not once per engine (see that method's doc).
  bool _mapPatinaListenersAttached = false;

  /// Guards [_ensureLocationPuckAttached] so the puck mounts (with a real
  /// [MapPatinaState] handle) exactly once [MapPatina] exists — same retry
  /// idiom as [_ensureMarkerOverlayProjectionsAttached], one `setState` swap
  /// and never touched again.
  bool _locationPuckAttached = false;

  /// Resolved once in [initState] -- the engine's tile cache directory,
  /// gating the [MapPatina] mount until it settles (see build()).
  late final Future<String> _cacheDirFuture;

  /// Debug capture. While held, the marker scene stops being applied, so the
  /// map keeps exactly the markers it had at the moment of capture and the
  /// frozen view quad can be inspected from any camera position. Clustering,
  /// selection and fetching all keep running underneath — the freeze is at
  /// the renderer so nothing debug-only reaches the providers.
  bool _captureFrozen = false;

  /// Whether the whole marker stack is hidden — for reading the map's own
  /// content without cards standing on it.
  bool _markersHidden = false;

  // ── Predict-and-pad culling ────────────────────────────────────────────────
  // The last exact unprojected-corners box and the zoom it was captured at —
  // the live-box approximation's baseline. Null until the first camera
  // settle, mirroring cameraViewportProvider's own null-until-first-idle
  // state.
  ViewportBounds? _lastRealRegion;
  double _zoomAtFetch = kInitialZoom;
  // The last bounds actually written to cameraViewportProvider — the
  // re-cull gate compares the approximated live box against this.
  ViewportBounds? _lastWrittenPad;

  // Camera tilt in degrees — the debug HUD text and PitchGlyph's live shape
  // both read this directly (raw, no transform needed).
  final _pitchNotifier = ValueNotifier<double>(0.0);
  // Debug HUD only — the physical camera distance (cameraDistanceMetres),
  // not the cluster bin model's effectiveDistanceMetres.
  final _distNotifier = ValueNotifier<double>(0.0);
  // Camera bearing in degrees, raw — CompassGlyph applies it to the needle's
  // rotation as-is.
  final _bearingNotifier = ValueNotifier<double>(0.0);
  // Camera zoom — ZoomGlyph reads this directly.
  final _zoomNotifier = ValueNotifier<double>(kInitialZoom);

  // Pitch/bearing snapshotted when a cluster panel opens (drill-in is always
  // birdseye), restored on close. Position/zoom are left as the panel leaves
  // them — cluster panels "stay" on close, only the viewing angle reverts.
  // A partial setCamera write only ever needs these two fields (see the
  // panelStackProvider listener in build()).
  /// Pitch held while a drill is open, restored on close — see
  /// [kDrillFlattensPitch]. Null whenever no drill is open.
  double? _preDrillPitch;

  /// Whether `clustersProvider` currently holds the open drill's *own*
  /// clusters, not the level it was opened from — needed because
  /// `ClustersNotifier.build` returns its last-good list while the worker
  /// recomputes. Cleared on open/close, set when the worker's reply lands.
  bool _drillClustersLanded = false;

  /// Diagnostic only — the pose [_applyDrillFit] last solved and wrote, and
  /// which of the drill's two stages produced it. [_onSettledPoseChanged]
  /// reads this to log the settle's delta from what was asked for, via
  /// `cameraLog`. Cleared when the drill closes. Nothing else may read this.
  ({String stage, double lat, double lng, double zoom})? _lastDrillFitRequest;

  // ── Panel insets ───────────────────────────────────────────────────────────

  double _lastAppliedInsetBottom = 0;
  double _lastAppliedInsetTop = 0;

  // The insets actually applied to the controller. The camera centres on the
  // middle of the inset-reduced area, so a projection that ignores them is
  // offset by half the panel height.
  EdgeInsets _appliedContentInsets = EdgeInsets.zero;

  /// Whether the camera has arrived at the framing the compose marker
  /// preview is drawn against -- the placement surface's own settle gate,
  /// armed and un-gated the same way (see [_applyPanelInsets] and
  /// [_onSettledPoseChanged]).
  bool _composeSettled = false;

  // True once the camera has settled from its last move — default true
  // since nothing has moved it yet.
  bool _cameraSettled = true;

  // Pose _onPoseChanged last saw, updated every call — read back on the
  // settled->moving flip to log what actually moved (see cameraLog's
  // recordCameraBusy call there). Null until the first pose tick.
  MapPose? _lastObservedPose;

  /// Forwards to [setState] for the `camera.dart` extension: `setState` is
  /// `@protected` on [State], so the analyzer
  /// rejects a direct call from an extension method even though the receiver
  /// is this exact state.
  void _setState(VoidCallback fn) => setState(fn);

  // ── Map lifecycle ──────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _cacheDirFuture = (widget.cacheDirResolver ?? _defaultCacheDirResolver)();
    if (settleProfiler.enabled) {
      SchedulerBinding.instance.addTimingsCallback(_recordFrameTimings);
    }
    _ensureMapPatinaListenersAttached();
    _ensureMarkerOverlayProjectionsAttached();
    _ensureLocationPuckAttached();
  }

  /// Swaps [_noProjections] for the mounted [MapPatinaState]'s real
  /// [MapPatinaState.projections] listenable, the first time that state
  /// exists — [_mapPatinaKey]'s target isn't available on the first frame or
  /// two ([build]'s `MapPatina` mount is gated on the async cache-dir
  /// resolution), so this re-arms itself via a post-frame callback until it
  /// is, exactly as `camera.dart`'s `_ensureMapPatinaListenersAttached`
  /// does for the pose listeners. One `setState` swap is enough: the
  /// listenable object itself then drives every further frame, with no
  /// further rebuild of this screen required.
  void _ensureMarkerOverlayProjectionsAttached() {
    if (_markerOverlayProjectionsAttached) return;
    if (_mapPatinaKey.currentState == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureMarkerOverlayProjectionsAttached();
      });
      return;
    }
    setState(() => _markerOverlayProjectionsAttached = true);
  }

  /// Mounts [LocationPuckDot]/[LocationPuckCone] against the real
  /// [MapPatinaState] the first time that state exists, re-arming via a
  /// post-frame callback until it does — same idiom as
  /// [_ensureMarkerOverlayProjectionsAttached]. Both stay unmounted (not
  /// painted with a null handle) until then, matching their own "nothing
  /// until the first fix" rule for the pre-attach gap too.
  void _ensureLocationPuckAttached() {
    if (_locationPuckAttached) return;
    if (_mapPatinaKey.currentState == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureLocationPuckAttached();
      });
      return;
    }
    setState(() => _locationPuckAttached = true);
  }

  @override
  void dispose() {
    _detachMapPatinaListeners();
    if (settleProfiler.enabled) {
      SchedulerBinding.instance.removeTimingsCallback(_recordFrameTimings);
    }
    _pitchNotifier.dispose();
    _distNotifier.dispose();
    _bearingNotifier.dispose();
    _zoomNotifier.dispose();
    _placement.dispose();
    _noProjections.dispose();
    super.dispose();
  }

  /// Splits each frame's build/raster duration into [settleProfiler] —
  /// raster-thread cost a Dart-side stopwatch elsewhere in this file can
  /// never see directly.
  void _recordFrameTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      settleProfiler.recordFrame(
        buildMs: timing.buildDuration.inMicroseconds / 1000,
        rasterMs: timing.rasterDuration.inMicroseconds / 1000,
      );
    }
  }

  /// Applies whatever [panelGeometryProvider] just published: the insets
  /// always, then the reframe a stale framing asks for. Ordering is
  /// [_reframeToFocal]'s own -- insets first, so the fit and the centre are
  /// solved against the band the sheet actually leaves.
  void _onPanelGeometryChanged(PanelGeometry? geometry) {
    if (geometry == null) {
      _resetInsetsForNoPanel();
      return;
    }
    if (geometry.framingStale) {
      _reframeToFocal(geometry.detent, geometry.fraction);
    } else {
      _applyPanelInsets(geometry.fraction);
    }
  }

  /// The insets a screen with no panel on it takes. During placement (surface
  /// active, no panel) the camera centre must equal the geometric screen
  /// centre, so they stay zero. Browse keeps the top inset to hold map
  /// attribution below the status bar.
  void _resetInsetsForNoPanel() {
    _lastAppliedInsetBottom = 0;
    _lastAppliedInsetTop = 0;
    final active = ref.read(composeProvider).active;
    _appliedContentInsets = active
        ? EdgeInsets.zero
        : EdgeInsets.only(top: MediaQuery.of(context).padding.top);
    _mapPatinaKey.currentState?.setInsets(_appliedContentInsets);
  }

  /// Drops the insets to zero for pin placement. Ahead of the panel-empty
  /// reset rather than waiting for it, so the placement camera write is never
  /// solved against the insets the panel left behind.
  void _zeroInsetsForPlacement() {
    _lastAppliedInsetBottom = 0;
    _lastAppliedInsetTop = 0;
    _appliedContentInsets = EdgeInsets.zero;
    _mapPatinaKey.currentState?.setInsets(EdgeInsets.zero);
  }

  /// Reserves extra top headroom, on top of the ordinary bottom/detent
  /// inset, whenever the compose surface is on top -- see
  /// [kComposeMarkerHeadroomPx]. Composing also re-centres the camera on
  /// every genuine change here: the engine's own idea of "centred" moves
  /// with the insets it's given, so a write that only changed insets, with
  /// no fresh camera call to match, would leave a settle event reporting
  /// itself arrived against a centre that already moved out from under it.
  void _applyPanelInsets(double fraction) {
    final composing =
        ref.read(panelStackProvider).lastOrNull is CreatePostEntry;
    final top =
        MediaQuery.of(context).padding.top +
        (composing ? kComposeMarkerHeadroomPx : 0.0);
    final bottom = MediaQuery.of(context).size.height * fraction;
    final unchanged =
        (bottom - _lastAppliedInsetBottom).abs() < 1.0 &&
        (top - _lastAppliedInsetTop).abs() < 1.0;
    if (unchanged) return;

    void apply() {
      _lastAppliedInsetBottom = bottom;
      _lastAppliedInsetTop = top;
      _appliedContentInsets = EdgeInsets.only(top: top, bottom: bottom);
      _mapPatinaKey.currentState?.setInsets(_appliedContentInsets);
    }

    if (!composing) {
      apply();
      return;
    }
    _setState(() {
      apply();
      _composeSettled = false;
    });
    final director = ref.read(mapDirectorProvider);
    final lat = director.focalLat;
    final lng = director.focalLng;
    if (lat != null && lng != null) {
      _mapPatinaKey.currentState?.setCamera(
        lng: lng,
        lat: lat,
        ease: _kCameraEaseDuration,
      );
    }
  }

  /// [build]'s outer gesture-lock GestureDetector's tap entry, mounted only
  /// while the map is locked (see [build]) — so it owns the whole gesture or
  /// none of it, and cannot double-dispatch one alongside [MapPatina]'s own
  /// `onTap`. Deliberately unguarded: whichever path received the pointer
  /// down must finish the tap even if the lock flips mid-gesture.
  void _onLockedMapTapUp(TapUpDetails details) {
    _tapDispatcher.onTap(details.localPosition);
  }

  /// A tap on bare map, routed through the director's tap policy: compose
  /// returns to pin placement, a surface whose gestures aren't live at this
  /// detent treats it as a yield bid, a drilled cluster drills out one level,
  /// and everything else is a no-op.
  void _onMapTap() {
    switch (ref.read(mapDirectorProvider).tapPolicy.onEmptyMap) {
      case EmptyMapTap.adjustPin:
        _placement.adjustPin();
      case EmptyMapTap.yieldDetent:
        _sheetHost.mapTapYield();
      case EmptyMapTap.drillOut:
        ref.read(panelStackProvider.notifier).pop();
      case EmptyMapTap.none:
        break;
    }
  }

  /// Reapplies panel insets for [fraction], then re-frames on the director's
  /// focal point. A drill (a focal carrying an extent) never fits at
  /// [PanelDetent.large] — only pans (see [_panToFocalCluster]); any other
  /// detent frames in two moves (see [_captureDrillFrame]). A focal without
  /// an extent just centres.
  void _reframeToFocal(PanelDetent detent, double fraction) {
    _applyPanelInsets(fraction);
    final director = ref.read(mapDirectorProvider);
    final lat = director.focalLat;
    final lng = director.focalLng;
    if (lat == null || lng == null) return;

    final extent = director.focalExtentMetres;
    if (extent == null) {
      _mapPatinaKey.currentState?.setCamera(
        lng: lng,
        lat: lat,
        ease: _kCameraEaseDuration,
      );
      return;
    }

    if (detent == PanelDetent.large) {
      _panToFocalCluster();
      return;
    }

    // Once the drill's own clusters have landed, re-framing means framing
    // them. Before that, `clustersProvider` still holds the level being
    // drilled *out* of (`build` returns its last good list on a miss), which
    // is why this reads an explicit flag rather than the list itself.
    if (_drillClustersLanded) {
      _frameDrillClusters();
      return;
    }
    _captureDrillFrame(lat: lat, lng: lng, extentMetres: extent);
  }

  /// Eases to [focalClusterIdProvider]'s current cluster centroid,
  /// lat/lng only. A no-op with no rested focal cluster, or one no longer
  /// in [clustersProvider].
  void _panToFocalCluster() {
    final clusterId = ref.read(focalClusterIdProvider);
    if (clusterId == null) return;
    final cluster = ref
        .read(clustersProvider)
        .where((c) => c.seed.id == clusterId)
        .firstOrNull;
    if (cluster == null) return;
    _mapPatinaKey.currentState?.setCamera(
      lng: cluster.centroid.lng,
      lat: cluster.centroid.lat,
      ease: _kCameraEaseDuration,
    );
  }

  /// The fixed insets a drill fit always solves against — medium's own,
  /// regardless of the detent actually applied (large's own insets would
  /// zoom out past what medium already framed).
  EdgeInsets _drillFitInsets() {
    final fraction = ref
        .read(panelUxPolicyProvider)
        .fractionFor(PanelDetent.medium);
    return EdgeInsets.only(
      top: MediaQuery.of(context).padding.top,
      bottom: MediaQuery.of(context).size.height * fraction,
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
    final state = _mapPatinaKey.currentState;
    if (state == null) return;
    final bounds = _boundsAround(
      lat: lat,
      lng: lng,
      metres: max(extentMetres, _kDrillCaptureFloorMetres),
    );
    _applyDrillFit(
      state,
      stage: 'capture',
      bounds: bounds,
      cards: drillCaptureCards(bounds),
      ease: _kCameraEaseDuration,
    );
  }

  /// The drill's second move: frames its sub-clusters exactly, marker cards
  /// included. Writes immediately, even mid-flight — the animator's retarget
  /// carries the in-flight track's own velocity into the new one, so the
  /// join reads as continuous motion rather than a stall-and-relaunch.
  void _frameDrillClusters() {
    final state = _mapPatinaKey.currentState;
    if (state == null) return;

    final clusters = ref.read(clustersProvider);
    if (clusters.isEmpty) return;
    // Live hulls only. `hullsFor` also returns the ghost stack — the level
    // being drilled out of — which would put the whole parent level in the
    // box and frame every drill identically.
    final pushes = hullPushesFor(ref.read(mapSceneProvider));
    final bounds = drillFitBounds(
      hulls: [
        for (final push in pushes)
          if (!push.isGhost) push.hull,
      ],
      clusters: clusters,
    );
    if (bounds == null) return;
    _applyDrillFit(
      state,
      stage: 'frame',
      bounds: bounds,
      cards: drillFitCards(clusters),
      ease: _kDrillFrameEaseDuration,
      hullCounts: (
        live: pushes.where((p) => !p.isGhost).length,
        ghost: pushes.where((p) => p.isGhost).length,
      ),
    );
  }

  /// Solves and applies one of the drill's two moves, recording what it
  /// asked for and what came back to [cameraLog].
  ///
  /// The record is here rather than at the call sites because a fit that
  /// returns null and a camera write the engine drops are both silent
  /// otherwise, and they look identical on device: the camera simply
  /// doesn't move.
  void _applyDrillFit(
    MapPatinaState state, {
    required String stage,
    required FitBounds bounds,
    required List<FitCardBox> cards,
    required Duration ease,
    ({int live, int ghost})? hullCounts,
  }) {
    final fit = state.cameraToFit(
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
      status = state.setCamera(
        lng: fit.lng,
        lat: fit.lat,
        zoom: fit.zoom,
        ease: ease,
      );
      _lastDrillFitRequest = (
        stage: stage,
        lat: fit.lat,
        lng: fit.lng,
        zoom: fit.zoom,
      );
    }
    cameraLog.recordDrillFit(
      stage: stage,
      minLng: bounds.minLng,
      minLat: bounds.minLat,
      maxLng: bounds.maxLng,
      maxLat: bounds.maxLat,
      cardCount: cards.length,
      liveHulls: hullCounts?.live,
      ghostHulls: hullCounts?.ghost,
      insetTop: _appliedContentInsets.top,
      insetRight: _appliedContentInsets.right,
      insetBottom: _appliedContentInsets.bottom,
      insetLeft: _appliedContentInsets.left,
      settled: _cameraSettled,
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

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    // Debug HUD readout — physical dist, cluster bin (the clustering key),
    // pitch, cluster count.
    final clusterBin = ref.watch(clusterBinProvider);
    final clusterCount = ref.watch(clustersProvider).length;
    final quadSplit = ref.watch(cameraQuadSplitProvider);
    final director = ref.watch(mapDirectorProvider);
    final debouncedFocalClusterId = ref.watch(focalClusterIdProvider);

    ref.listen(locationProvider, (_, next) {
      next.whenData(_location.onFix);
    });

    ref.listen(mapSceneProvider, (prev, scene) {
      if (_captureFrozen) return;
      // Guarded rather than folded into the recorder: the comparison walks
      // every marker, and it is measurement alone.
      if (settleProfiler.enabled) {
        settleProfiler.recordMarkerModelMint(
          markersChanged: !listEquals(prev?.markers, scene.markers),
        );
      }
      setState(
        () => _markerOverlayModel = markerOverlayModelFor(
          scene,
          previous: _markerOverlayModel,
        ),
      );
      final mapPatinaState = _mapPatinaKey.currentState;
      if (mapPatinaState != null) {
        _hullsBinding.apply(
          scene,
          setHulls: mapPatinaState.setHulls,
          setHullStyles: mapPatinaState.setHullStyles,
          opacity: ref.read(mapDirectorProvider).contentOpacity,
        );
      }
    });

    // Pre-mask far cells, not the scene's disc-masked slice: patina renders
    // everywhere. The engine re-applies its own last-set cells across engine
    // recreation, so only a genuine change needs pushing here.
    ref.listen(mapDataProvider.select((s) => s.far), (_, far) {
      _mapPatinaKey.currentState?.setPatinaCells(patinaCellsFor(far));
    });

    // A drill opening or closing invalidates whatever clusters are in hand:
    // until the worker answers, `clustersProvider` still holds the level being
    // left. Cleared here so the capture move runs off the tapped cluster and
    // nothing frames the wrong level.
    ref.listen(mapDirectorProvider.select((d) => d.drillScope), (prev, next) {
      cameraLog.recordDrillTrigScope(
        prevSeedId: prev?.seedId,
        nextSeedId: next?.seedId,
        landed: _drillClustersLanded,
      );
      _drillClustersLanded = false;
      _lastDrillFitRequest = null;
    });

    // The drill's second move: its sub-clusters arriving from the worker is
    // the first moment their hulls and cards can be framed exactly. Guarded on
    // the drill still being open — a reply can land late (measured at up to
    // 654ms on a Pixel 3), and a late one must not re-frame a drill the user
    // has already left.
    ref.listen(clustersProvider, (_, next) {
      final drillScope = ref.read(mapDirectorProvider).drillScope;
      cameraLog.recordDrillTrigClusters(
        clusterCount: next.length,
        hasDrillScope: drillScope != null,
        landed: _drillClustersLanded,
        settled: _cameraSettled,
      );
      if (drillScope == null) return;
      _drillClustersLanded = true;
      _frameDrillClusters();
    });

    // A drill reframes the camera (position/zoom, via _reframeToFocal) but
    // never re-aims it: bearing is untouched in both directions, and pitch
    // only if kDrillFlattensPitch. Keyed on drillScope rather than the top
    // panel entry, so a post detail pushed over a drill — or one drill
    // replacing another — is not mistaken for a close.
    ref.listen(mapDirectorProvider.select((d) => d.drillScope != null), (
      wasDrilled,
      isDrilled,
    ) {
      if (!kDrillFlattensPitch || wasDrilled == isDrilled) return;
      final state = _mapPatinaKey.currentState;
      if (isDrilled) {
        _preDrillPitch = state?.pose.value?.pitch;
        state?.setCamera(pitch: 0, ease: _kCameraEaseDuration);
      } else {
        final pitch = _preDrillPitch;
        _preDrillPitch = null;
        if (pitch != null) {
          state?.setCamera(pitch: pitch, ease: _kCameraEaseDuration);
        }
      }
    });

    // Large-detent drill focal pan (see [_panToFocalCluster]); medium never
    // reacts here — its own fit already frames everything.
    ref.listen(focalClusterIdProvider, (prev, next) {
      if (next == null || next == prev) return;
      if (ref.read(panelDetentProvider) != PanelDetent.large) return;
      _panToFocalCluster();
    });

    // The sheet's own settles, and the reframes a moved focal point asks
    // for, both arrive here (see [PanelSheetHost]) rather than as direct
    // calls from the panel code.
    ref.listen(panelGeometryProvider, (_, geometry) {
      _onPanelGeometryChanged(geometry);
    });

    return Scaffold(
      key: const Key('map-screen'),
      // The keyboard moves neither the map nor the panel over it; inputs
      // that must clear it pad against the inset themselves.
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          // The engine mount itself. cacheDir must be a resolved filesystem
          // path before MapPatina can construct (it's a required,
          // non-nullable constructor param) so the slot stays empty for the
          // one platform-channel round trip path_provider takes — invisible
          // in practice.
          //
          // Gesture lock: a blanket IgnorePointer disables every map gesture
          // at once while director.locked is true — no per-gesture
          // granularity at this layer. A locked surface can still expect a tap: a
          // cluster drill is `AnchorMode.scene`, which locks pan at every
          // detent by design, yet its own map strip is exactly where a
          // sub-cluster tap must land, and fresh-create compose locks the
          // whole surface while still routing a bare-map tap to adjust-pin.
          // The outer GestureDetector sits above the lock (opaque, so it
          // claims the hit regardless of whether the ignored child would
          // have) and is this dispatch's second entry point for exactly that
          // gap — a no-op whenever unlocked, since MapPatina's own onTap
          // already owns that case and both firing would double-dispatch.
          // The tap handler is mounted only while locked, so it and the
          // IgnorePointer below read director.locked from this one build and
          // cannot disagree. Handing it a null callback builds no tap
          // recogniser at all, so a pointer that went down on an unlocked map
          // can never be claimed here later — the drill's own push flips the
          // lock mid-gesture, which a callback-time guard would read too late.
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: director.locked ? _onLockedMapTapUp : null,
            child: IgnorePointer(
              ignoring: director.locked,
              child: FutureBuilder<String>(
                future: _cacheDirFuture,
                builder: (context, snapshot) {
                  final cacheDir = snapshot.data;
                  if (cacheDir == null) return const SizedBox.expand();
                  return MapPatina(
                    key: _mapPatinaKey,
                    cacheDir: cacheDir,
                    apiKey: apiKey,
                    markerPoints: _markerOverlayModel.points,
                    initialPose: _kInitialMapPose,
                    onTap: _tapDispatcher.onTap,
                  );
                },
              ),
            ),
          ),
          // IgnorePointer keeps tap authority with MapPatina.onTap above; the
          // dots/cards/connectors track [MapPatinaState.projections]
          // directly, no rebuild on this screen per frame. Unmounted while
          // [_markersHidden] — the debug toggle's whole effect.
          if (!_markersHidden)
            IgnorePointer(
              // One Opacity over the whole overlay rather than a factor
              // threaded into every painter: dots, cards and connectors all
              // have to fade together, and they are already one subtree.
              child: Opacity(
                opacity: director.contentOpacity,
                child: MarkerOverlay(
                  model: _markerOverlayModel,
                  projections: _markerOverlayProjectionsAttached
                      ? _mapPatinaKey.currentState!.projections
                      : _noProjections,
                  focalMarkerId: debouncedFocalClusterId,
                  bypassPriorityFade: director.drillScope != null,
                  cardRegistry: _markerCards,
                ),
              ),
            ),
          // The compose surface's own marker, standing in for the pin during
          // fresh compose and edit-draft alike — a sibling of the overlay
          // above, deliberately outside its content-opacity fade: it isn't
          // faded and isn't a real marker.
          ComposeMarkerPreviewHost(
            insets: _appliedContentInsets,
            settled: _composeSettled,
            body: _placement.composeBody,
          ),
          // The placeholder puck: topmost map content, above the marker
          // overlay and the compose preview alike, and — unlike either —
          // outside the content-opacity fade above: it stays visible across
          // browse, placement and compose. Cone under dot (adjacent Stack
          // entries — the cone is free to re-slot, even engine-side, without
          // an app-side change). Package-owned and self-updating off
          // MapPatinaState.locationPuckVertices; this screen only feeds
          // setLocation (see MapLocationCoordinator) and mounts both parts.
          if (_locationPuckAttached) ...[
            LocationPuckCone(mapState: _mapPatinaKey.currentState!),
            LocationPuckDot(mapState: _mapPatinaKey.currentState!),
          ],
          if (kMapDebug)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                child: Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          _pitchNotifier,
                          _distNotifier,
                        ]),
                        builder: (_, _) => Text(
                          'dist ${_distNotifier.value.toStringAsFixed(0)} m  '
                          'bin $clusterBin  '
                          'pitch${_pitchNotifier.value.toStringAsFixed(0)}°  '
                          'clusters$clusterCount\n'
                          '${quadSplit == null ? 'quad —' : 'cells '
                                    '${quadSplit.cellsOn} on '
                                    '${quadSplit.cellsOff} off   '
                                    'markers ${quadSplit.markersOn} on '
                                    '${quadSplit.markersOff} off'}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (kMapDebug)
            Positioned(
              top: 0,
              right: 8,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.only(top: 44),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FloatingActionButton.small(
                        heroTag: 'captureQuad',
                        backgroundColor: _captureFrozen
                            ? kCaptureQuadColor
                            : Colors.black54,
                        foregroundColor: Colors.white,
                        onPressed: _toggleCapture,
                        child: Icon(
                          _captureFrozen ? Icons.play_arrow : Icons.pause,
                        ),
                      ),
                      const SizedBox(height: 8),
                      FloatingActionButton.small(
                        heroTag: 'markerVisibility',
                        backgroundColor: _markersHidden
                            ? kCaptureQuadColor
                            : Colors.black54,
                        foregroundColor: Colors.white,
                        onPressed: _toggleMarkers,
                        child: Icon(
                          _markersHidden
                              ? Icons.visibility_off
                              : Icons.visibility,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (!director.locked) ...[
            CameraControlsColumn(
              bearingDegrees: _bearingNotifier,
              zoom: _zoomNotifier,
              tiltDegrees: _pitchNotifier,
              onCompassTap: _resetCompass,
              onCompassDrag: _onCompassDrag,
              compassHoldStart: _bearingHoldStart,
              onZoomTap: _resetZoom,
              onZoomDrag: _onZoomDrag,
              zoomHoldStart: _zoomHoldStart,
              onPitchTap: _cyclePitch,
              onPitchDrag: _onPitchDrag,
              pitchHoldStart: _pitchHoldStart,
              onRecentre: _location.recentre,
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 24 + MediaQuery.of(context).padding.bottom,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  FloatingActionButton.small(
                    heroTag: 'filter',
                    onPressed: () async {
                      await showModalBottomSheet(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => const FilterSheet(),
                      );
                    },
                    child: const Icon(Icons.tune),
                  ),
                  const SizedBox(width: 16),
                  ValueListenableBuilder<bool>(
                    valueListenable: _placement.fabLoading,
                    builder: (_, loading, _) => FloatingActionButton(
                      key: const Key('fab-create'),
                      heroTag: 'create',
                      onPressed: loading ? null : _placement.tapCreateFab,
                      child: loading
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.push_pin),
                    ),
                  ),
                  const SizedBox(width: 16),
                  FloatingActionButton.small(
                    key: const Key('fab-profile'),
                    heroTag: 'profile',
                    onPressed: _openProfile,
                    child: const Icon(Icons.person),
                  ),
                ],
              ),
            ),
          ],
          // Tile credit disclosure. Always mounted, on the FAB row's own
          // bottom line -- an open panel sheet (last in this Stack) covers
          // it on its own, so there's no visibility state to manage here.
          Positioned(
            right: _kAttributionRightMargin,
            bottom: 24 + MediaQuery.of(context).padding.bottom,
            child: const AttributionButton(),
          ),
          Positioned.fill(
            child: PinPlacementSurface(
              controller: _placement,
              engine: _engine,
              location: _location,
              tapDispatcher: _tapDispatcher,
              cameraEase: _kCameraEaseDuration,
              onZeroPanelInsets: _zeroInsetsForPlacement,
            ),
          ),
          Positioned.fill(
            child: PanelSheetHost(
              controller: _sheetHost,
              placement: _placement,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openProfile() async {
    final ok = await requireAuth(ref, reason: 'view your profile');
    if (ok && mounted) {
      ref.read(panelStackProvider.notifier).push(const ProfileEntry());
    }
  }
}
