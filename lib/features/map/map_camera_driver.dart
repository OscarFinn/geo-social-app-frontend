/// The map screen's camera: what the engine's pose ticks and settles drive
/// (HUD glyphs, the cluster bin, the viewport cull, the live reselection
/// gate, the settle publish), what the camera controls write, and the insets
/// and reframe a panel settle asks for.
///
/// Everything here reaches the engine through [MapEngineHandle], so the
/// screen's camera behaviour is one object rather than a listener block in a
/// widget.
library;

import 'dart:math';
import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart' show ValueListenable, kDebugMode;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:map_patina/map_patina.dart' show MapPose, MapView, MapViewQuad;

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show CornerPair;
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/engines/mercator.dart'
    show mercatorXFraction, mercatorYFraction;
import 'package:geo_social/core/navigation/panel_geometry_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart'
    show PanelDetent;
import 'package:geo_social/core/observability/camera_log.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/core/widgets/hold_adjust_engine.dart'
    show wrapDegrees;
import '../posts/create_post_provider.dart';
import './camera_live_provider.dart';
import './camera_pitch_stops.dart';
import './camera_settled_provider.dart';
import './camera_viewport_provider.dart';
import './cluster_bin_provider.dart';
import './clusters_provider.dart';
import './deferred_engine_write.dart';
import './drill_choreographer.dart';
import './map_director_provider.dart';
import './map_location_coordinator.dart';
import './ui/camera_control_glyphs.dart';
import './ui/map_screen/compose_marker_preview.dart'
    show kComposeMarkerHeadroomPx;
import './ui/map_screen/map_engine_host.dart';
import './ui/map_screen/pin_placement_surface.dart' show PinPlacementController;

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

/// Fraction of viewport size the camera must pan before new markers are loaded
/// mid-movement. Tunable.
const kLiveCameraMarginFraction = 0.1;

/// Minimum time between mid-movement marker loads. Zero leaves the pan
/// distance as the only gate. Tunable.
const kLiveCameraMinPublishInterval = Duration(milliseconds: 200);

/// Number of poses a pitch tap cycles through. Tunable.
const _kPitchStopCount = 3;

/// Tilt is never shown as a number, so the poses are free to be the
/// perceptually even ones rather than round degrees. Deliberately unrelated
/// to the pitch rail's own even ruler (see `ui/camera_controls_column.dart`).
final _pitchStops = pitchStopsDegrees(
  count: _kPitchStopCount,
  maxTiltDegrees: kPitchGlyphMaxTiltDegrees,
);

/// One [MapEngineHandle.unprojectPoints] capture of the viewport's four
/// screen corners: the ground/screen pairs [CameraSettled.quad] publishes,
/// and the lat/lng bounding box the cull providers key on — both come from
/// the same unproject call, so they can never disagree about which settle
/// produced them.
typedef _CornerCapture = ({List<CornerPair> pairs, ViewportBounds bounds});

/// The framing the compose marker preview is drawn against: the content
/// insets the engine currently holds, and whether the camera has arrived at
/// them.
typedef ComposeFraming = ({EdgeInsets insets, bool settled});

class MapCameraDriver {
  /// Takes the engine, the screen's `ref` and `context`, the location writes
  /// (a pose tick is where the one-shot centre-on-user can finally fire),
  /// the placement surface's settle gate, and the ease every non-hold camera
  /// write this screen makes takes.
  MapCameraDriver(
    this._engine,
    this._ref,
    this._context,
    this._location,
    this._placement,
    this._cameraEase, {
    this.liveCameraMarginFraction = kLiveCameraMarginFraction,
    this.liveCameraMinPublishInterval = kLiveCameraMinPublishInterval,
  });

  final MapEngineHandle _engine;
  final WidgetRef _ref;

  /// The map screen's own context, for the viewport metrics the settle chain
  /// and the inset math read. Held rather than passed per call: it outlives
  /// every camera move here, exactly as the screen state that owns this does.
  final BuildContext _context;

  final MapLocationCoordinator _location;
  final PinPlacementController _placement;
  final Duration _cameraEase;
  final double liveCameraMarginFraction;
  final Duration liveCameraMinPublishInterval;

  /// The drill's own camera moves. Owned here because the two share state in
  /// both directions — the drill's fits are written against this driver's
  /// insets and settle flag, and a settle logs its delta from the drill's
  /// last requested pose.
  late final DrillChoreographer _drill = DrillChoreographer(
    _engine,
    _ref,
    _context,
    _cameraEase,
    () => (insets: appliedContentInsets, settled: _cameraSettled),
  );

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

  /// Live camera values, for the control glyphs and the debug HUD.
  ValueListenable<double> get tiltDegrees => _pitchNotifier;
  ValueListenable<double> get distanceMetres => _distNotifier;
  ValueListenable<double> get bearingDegrees => _bearingNotifier;
  ValueListenable<double> get zoom => _zoomNotifier;

  final _composeFraming = ValueNotifier<ComposeFraming>((
    insets: EdgeInsets.zero,
    settled: false,
  ));

  /// The compose marker preview's framing — the insets actually applied to
  /// the engine, and its own settle gate. The camera centres on the middle
  /// of the inset-reduced area, so a preview that ignored them would be
  /// offset by half the panel height.
  ValueListenable<ComposeFraming> get composeFraming => _composeFraming;

  /// The insets last applied to the engine.
  EdgeInsets get appliedContentInsets => _composeFraming.value.insets;

  double _lastAppliedInsetBottom = 0;
  double _lastAppliedInsetTop = 0;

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

  // ── Live reselection gate ──────────────────────────────────────────────────
  // The engine view last seen by a pose tick. The engine hands back the same
  // instance for an unmoved camera, so identity alone answers "nothing to do"
  // before any arithmetic runs.
  MapView? _lastObservedView;
  // Box of the quad last handed to cameraLiveProvider, and the clock the
  // cadence floor measures from. Both null/unstarted until the first publish.
  ViewportBounds? _lastLiveQuadBounds;
  final _sinceLivePublish = Stopwatch();

  // True once the camera has settled from its last move — default true
  // since nothing has moved it yet.
  bool _cameraSettled = true;

  // Pose _onPoseChanged last saw, updated every call — read back on the
  // settled->moving flip to log what actually moved (see cameraLog's
  // recordCameraBusy call there). Null until the first pose tick.
  MapPose? _lastObservedPose;

  final _subscriptions = <ProviderSubscription<Object?>>[];

  // Gate on the deferred panel-geometry write: a screen torn down between the
  // listener firing and the frame ending must not reach the engine or _ref.
  bool _disposed = false;

  // Scheduler phases a pose handler has already been seen writing providers
  // in, so [_notePoseWritePhase] records each one once instead of per tick.
  final _notedTickPhases = <SchedulerPhase>{};
  final _notedSettlePhases = <SchedulerPhase>{};

  // ── Lifecycle ──────────────────────────────────────────────────────────────

  /// Starts the settle profiler's frame-timing feed (see
  /// [_recordFrameTimings]). Paired with [dispose].
  void start() {
    if (settleProfiler.enabled) {
      SchedulerBinding.instance.addTimingsCallback(_recordFrameTimings);
    }
  }

  /// Subscribes to the engine's pose and settle streams. Called once, when
  /// [MapEngineHost] reports the state exists — the streams are owned by that
  /// state, which survives engine recreation, so this never re-runs.
  void attachEngineListeners() {
    _engine.poseListenable?.addListener(_onPoseChanged);
    _engine.settledPoseListenable?.addListener(_onSettledPoseChanged);
  }

  void dispose() {
    _disposed = true;
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    _drill.dispose();
    _engine.poseListenable?.removeListener(_onPoseChanged);
    _engine.settledPoseListenable?.removeListener(_onSettledPoseChanged);
    if (settleProfiler.enabled) {
      SchedulerBinding.instance.removeTimingsCallback(_recordFrameTimings);
    }
    _pitchNotifier.dispose();
    _distNotifier.dispose();
    _bearingNotifier.dispose();
    _zoomNotifier.dispose();
    _composeFraming.dispose();
  }

  /// The camera's reactions to the app's state, registered once from the map
  /// screen's `initState` (see `_MapScreenState.initState`). Registration
  /// order is the screen's own: the drill's listeners first, so a drill
  /// scope change is resolved before the geometry it reframes against.
  void registerListeners() {
    _drill.registerListeners();

    // The sheet's own settles, and the reframes a moved focal point asks
    // for, both arrive here (see `panel_sheet_host.dart`) rather than as
    // direct calls from the panel code.
    //
    // Deferred to the frame's end because this listener runs inside the
    // refresh pass that published the geometry, and everything below it
    // writes the live engine — which answers with a pose in the same call,
    // whose handlers write providers that pass has already rebuilt (see
    // [writeOutsideRefreshPass]).
    final geometrySubscription = _ref.listenManual(panelGeometryProvider, (
      _,
      geometry,
    ) {
      writeOutsideRefreshPass(
        () => _onPanelGeometryChanged(geometry),
        alive: () => !_disposed,
      );
    });
    _subscriptions.add(geometrySubscription);
  }

  /// Splits each frame's build/raster duration into [settleProfiler] —
  /// raster-thread cost a Dart-side stopwatch elsewhere can never see
  /// directly.
  void _recordFrameTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      settleProfiler.recordFrame(
        buildMs: timing.buildDuration.inMicroseconds / 1000,
        rasterMs: timing.rasterDuration.inMicroseconds / 1000,
      );
    }
  }

  // ── Panel insets ───────────────────────────────────────────────────────────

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

  /// Writes [insets] to the engine and republishes the compose framing, whose
  /// [ComposeFraming.settled] gate is left alone unless [settled] says
  /// otherwise.
  void _writeInsets(EdgeInsets insets, {bool? settled}) {
    _composeFraming.value = (
      insets: insets,
      settled: settled ?? _composeFraming.value.settled,
    );
    _engine.setInsets(insets);
  }

  /// The insets a screen with no panel on it takes. During placement (surface
  /// active, no panel) the camera centre must equal the geometric screen
  /// centre, so they stay zero. Browse keeps the top inset to hold map
  /// attribution below the status bar.
  void _resetInsetsForNoPanel() {
    _lastAppliedInsetBottom = 0;
    _lastAppliedInsetTop = 0;
    final active = _ref.read(composeProvider).active;
    _writeInsets(
      active
          ? EdgeInsets.zero
          : EdgeInsets.only(top: MediaQuery.of(_context).padding.top),
    );
  }

  /// Drops the insets to zero for pin placement. Ahead of the panel-empty
  /// reset rather than waiting for it, so the placement camera write is never
  /// solved against the insets the panel left behind.
  void zeroInsetsForPlacement() {
    _lastAppliedInsetBottom = 0;
    _lastAppliedInsetTop = 0;
    _writeInsets(EdgeInsets.zero);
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
        _ref.read(panelStackProvider).lastOrNull is CreatePostEntry;
    final top =
        MediaQuery.of(_context).padding.top +
        (composing ? kComposeMarkerHeadroomPx : 0.0);
    final bottom = MediaQuery.of(_context).size.height * fraction;
    final unchanged =
        (bottom - _lastAppliedInsetBottom).abs() < 1.0 &&
        (top - _lastAppliedInsetTop).abs() < 1.0;
    if (unchanged) return;

    _lastAppliedInsetBottom = bottom;
    _lastAppliedInsetTop = top;
    _writeInsets(
      EdgeInsets.only(top: top, bottom: bottom),
      settled: composing ? false : null,
    );
    if (!composing) return;

    final director = _ref.read(mapDirectorProvider);
    final lat = director.focalLat;
    final lng = director.focalLng;
    if (lat != null && lng != null) {
      _engine.setCamera(lng: lng, lat: lat, ease: _cameraEase);
    }
  }

  /// Reapplies panel insets for [fraction], then re-frames on the director's
  /// focal point. A focal carrying an extent is a drill, and its framing is
  /// [DrillChoreographer]'s; one without just centres.
  void _reframeToFocal(PanelDetent detent, double fraction) {
    _applyPanelInsets(fraction);
    final director = _ref.read(mapDirectorProvider);
    final lat = director.focalLat;
    final lng = director.focalLng;
    if (lat == null || lng == null) return;

    final extent = director.focalExtentMetres;
    if (extent == null) {
      _engine.setCamera(lng: lng, lat: lat, ease: _cameraEase);
      return;
    }

    _drill.reframe(detent: detent, lat: lat, lng: lng, extentMetres: extent);
  }

  // ── Pose and settle ────────────────────────────────────────────────────────

  /// Leaves a breadcrumb the first time a pose handler writes providers while
  /// the framework is mid-frame — the shape of a pose that came back inside
  /// someone else's cascade rather than from the engine at rest. A recurrence
  /// of the re-entrant-rebuild fault then names the ingress in its own trail,
  /// which the thrown stack never can: it unwinds through the victim
  /// provider's flush, not the write that dirtied it. Debug-only, and once
  /// per phase per handler — never per tick.
  void _notePoseWritePhase(String source, Set<SchedulerPhase> noted) {
    if (!kDebugMode) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle || !noted.add(phase)) return;
    faultLog.crumb('camera', '$source wrote providers during $phase');
  }

  /// Evaluates a camera pose against [clusterBinProvider]. Called from both
  /// [_onPoseChanged], so a bin crossing swaps the display mid-gesture, and
  /// [_onSettledPoseChanged] to confirm the settle, keeping every parameter
  /// besides zoom/latDeg in one place. The notifier's hysteresis decides
  /// whether a boundary is actually crossed, so a per-frame call doesn't
  /// thrash.
  ///
  /// viewportRatio stays 1.0 until a compact/drill-in view feeds a smaller
  /// window.
  void _evaluateClusterBin({required double zoom, required double latDeg}) {
    _ref
        .read(clusterBinProvider.notifier)
        .update(
          effectiveDistanceMetres(
            zoom: zoom,
            latDeg: latDeg,
            viewportRatio: 1.0,
          ),
        );
  }

  /// Unprojects the viewport's four screen corners through
  /// [MapEngineHandle.unprojectPoints] (synchronous) into ground/screen
  /// corner pairs and the lat/lng box they bound. Null with no live engine.
  _CornerCapture? _captureViewportCorners(Size viewportSize) {
    final w = viewportSize.width;
    final h = viewportSize.height;
    final screen = Float64List.fromList([0, 0, w, 0, 0, h, w, h]);
    // The one native call this method makes -- see the doc above on why it's
    // kept off the per-tick path; a settle (e.g. a drill landing) still pays
    // it once, synchronously, so it gets its own span.
    final stopwatch = markerProfiler.running ? (Stopwatch()..start()) : null;
    final lngLat = _engine.unprojectPoints(screen);
    if (stopwatch != null) {
      markerProfiler.recordSpan(
        SpanName.viewportUnproject,
        stopwatch.elapsedMicroseconds / 1000,
      );
    }
    if (lngLat == null) return null;

    final pairs = [
      for (var i = 0; i < 4; i++)
        (
          ground: (
            mx: mercatorXFraction(lngLat[i * 2]),
            my: mercatorYFraction(lngLat[i * 2 + 1]),
          ),
          screen: (sx: screen[i * 2], sy: screen[i * 2 + 1]),
        ),
    ];
    final lats = [for (var i = 0; i < 4; i++) lngLat[i * 2 + 1]];
    final lngs = [for (var i = 0; i < 4; i++) lngLat[i * 2]];
    final bounds = (
      minLat: lats.reduce(min),
      maxLat: lats.reduce(max),
      minLng: lngs.reduce(min),
      maxLng: lngs.reduce(max),
    );
    return (pairs: pairs, bounds: bounds);
  }

  /// Builds the pose record the settle and live publishes share, so the
  /// two can never describe the same camera differently.
  SettledCameraPose _poseInputs(MapPose pose, Size viewportSize) {
    final insets = appliedContentInsets;
    return (
      targetLat: pose.lat,
      targetLng: pose.lng,
      zoom: pose.zoom,
      bearingDegrees: pose.bearing,
      tiltDegrees: pose.pitch,
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      insetTop: insets.top,
      insetBottom: insets.bottom,
      insetLeft: insets.left,
      insetRight: insets.right,
    );
  }

  /// Converts the engine's live quad into the same ground/screen pairs a
  /// settle capture produces.
  List<CornerPair> _cornerPairsFromViewQuad(
    MapViewQuad quad,
    Size viewportSize,
  ) {
    final w = viewportSize.width;
    final h = viewportSize.height;
    final corners = [
      (quad.topLeftLng, quad.topLeftLat, 0.0, 0.0),
      (quad.topRightLng, quad.topRightLat, w, 0.0),
      (quad.bottomLeftLng, quad.bottomLeftLat, 0.0, h),
      (quad.bottomRightLng, quad.bottomRightLat, w, h),
    ];
    return [
      for (final (lng, lat, sx, sy) in corners)
        (
          ground: (mx: mercatorXFraction(lng), my: mercatorYFraction(lat)),
          screen: (sx: sx, sy: sy),
        ),
    ];
  }

  /// Lat/lng box around [quad]'s corners — what the pan-distance gate
  /// measures against.
  ViewportBounds _viewQuadBounds(MapViewQuad quad) {
    final lats = [
      quad.topLeftLat,
      quad.topRightLat,
      quad.bottomLeftLat,
      quad.bottomRightLat,
    ];
    final lngs = [
      quad.topLeftLng,
      quad.topRightLng,
      quad.bottomLeftLng,
      quad.bottomRightLng,
    ];
    return (
      minLat: lats.reduce(min),
      maxLat: lats.reduce(max),
      minLng: lngs.reduce(min),
      maxLng: lngs.reduce(max),
    );
  }

  /// Publishes one camera to [cameraLiveProvider] and restarts the pan gate
  /// from it. [quadBounds] is null only when the corner capture failed; the
  /// gate then keeps measuring from the last quad it had.
  void _publishLiveCamera(
    SettledCameraPose pose,
    List<CornerPair>? quad,
    ViewportBounds? quadBounds,
  ) {
    _ref.read(cameraLiveProvider.notifier).update(pose, quad: quad);
    if (quadBounds != null) _lastLiveQuadBounds = quadBounds;
    _sinceLivePublish
      ..reset()
      ..start();
  }

  /// Loads markers mid-movement: publishes once the camera has panned past
  /// [liveCameraMarginFraction], at most once per
  /// [liveCameraMinPublishInterval].
  void _maybePublishLiveCamera(MapView view, Size viewportSize) {
    final bounds = _viewQuadBounds(view.quad);
    final last = _lastLiveQuadBounds;
    if (last != null &&
        boundsContains(padBounds(last, liveCameraMarginFraction), bounds)) {
      return;
    }
    if (_sinceLivePublish.isRunning &&
        _sinceLivePublish.elapsed < liveCameraMinPublishInterval) {
      return;
    }
    if (markerProfiler.running && last != null) {
      markerProfiler.recordGate(_escapeFraction(last, bounds));
    }
    _publishLiveCamera(
      _poseInputs(view.pose, viewportSize),
      _cornerPairsFromViewQuad(view.quad, viewportSize),
      bounds,
    );
  }

  /// How far [now] reaches past [last], as a fraction of [last]'s own span —
  /// the same quantity [liveCameraMarginFraction] is expressed in, so a
  /// logged escape reads directly against the tunable that gated it.
  /// Measurement only.
  double _escapeFraction(ViewportBounds last, ViewportBounds now) {
    final latSpan = last.maxLat - last.minLat;
    final lngSpan = last.maxLng - last.minLng;
    if (latSpan <= 0 || lngSpan <= 0) return 0;
    return [
      (last.minLat - now.minLat) / latSpan,
      (now.maxLat - last.maxLat) / latSpan,
      (last.minLng - now.minLng) / lngSpan,
      (now.maxLng - last.maxLng) / lngSpan,
    ].reduce(max);
  }

  /// Recomputes the exact viewport cull bounds via [_captureViewportCorners]
  /// and writes both cull providers. Called mid-gesture only once
  /// [_onPoseChanged]'s cheap [approximateLiveBounds] estimate says the
  /// last-written pad has been outrun.
  void _recomputeViewportBounds(Size viewportSize, double zoom) {
    final capture = _captureViewportCorners(viewportSize);
    if (capture == null) return;
    _lastRealRegion = capture.bounds;
    _zoomAtFetch = zoom;
    final padded = padBounds(capture.bounds, kCullPadFraction);
    _lastWrittenPad = padded;
    _ref.read(cameraViewportProvider.notifier).update(padded);
  }

  /// Camera-settle chain: publishes [cameraSettledProvider] and
  /// [cameraLiveProvider] from one capture (pose and quad together, one
  /// notification each), recomputes the viewport cull bounds, and confirms
  /// the cluster bin/ladder settle.
  void _onSettledPoseChanged() {
    final pose = _engine.settledPoseListenable?.value;
    if (pose == null) return;
    _notePoseWritePhase('settle', _notedSettlePhases);
    settleProfiler.beginSettle(zoom: pose.zoom);
    _cameraSettled = true;

    // Un-gates the placement overlays once the camera has actually reached
    // the framing they are drawn against (see
    // [PinPlacementController.markPlacementSettled]).
    if (_ref.read(composeProvider).active) {
      _placement.markPlacementSettled();
    }

    // Same un-gate for the compose marker preview, keyed on composing rather
    // than active/panelOpen separately -- the director's own transition
    // checks use the same flag.
    if (!_composeFraming.value.settled &&
        _ref.read(mapDirectorProvider).composing) {
      _composeFraming.value = (
        insets: _composeFraming.value.insets,
        settled: true,
      );
    }

    if (_ref.read(mapDirectorProvider).drillScope != null) {
      final requested = _drill.lastFitRequest;
      cameraLog.recordDrillSettle(
        poseLat: pose.lat,
        poseLng: pose.lng,
        poseZoom: pose.zoom,
        requestedStage: requested?.stage,
        deltaLat: requested == null ? null : pose.lat - requested.lat,
        deltaLng: requested == null ? null : pose.lng - requested.lng,
        deltaZoom: requested == null ? null : pose.zoom - requested.zoom,
      );
    }

    final viewportSize = MediaQuery.of(_context).size;
    final settledPose = _poseInputs(pose, viewportSize);

    _bearingNotifier.value = pose.bearing;
    _pitchNotifier.value = pose.pitch;
    _zoomNotifier.value = pose.zoom;
    _distNotifier.value = cameraDistanceMetres(
      zoom: pose.zoom,
      latDeg: pose.lat,
      viewportHeightPx: viewportSize.height,
    );
    _evaluateClusterBin(zoom: pose.zoom, latDeg: pose.lat);
    // Resumes the ladder drain the gesture paused (see
    // ClustersNotifier.markCameraBusy).
    _ref.read(clustersProvider.notifier).markCameraIdle();

    // One combined write regardless of capture outcome: a failed capture
    // (no live engine) omits quad, which leaves it at its previous value —
    // see CameraSettledNotifier.update.
    final capture = _captureViewportCorners(viewportSize);
    // Unconditional, unlike the move-time gate: a settle is the camera's
    // final word, so selection ends every move against exact corners rather
    // than whichever mid-move quad last cleared the margin.
    _publishLiveCamera(settledPose, capture?.pairs, capture?.bounds);
    _ref
        .read(cameraSettledProvider.notifier)
        .update(settledPose, quad: capture?.pairs);
    if (capture == null) return;
    _lastRealRegion = capture.bounds;
    _zoomAtFetch = pose.zoom;
    final padded = padBounds(capture.bounds, kCullPadFraction);
    _lastWrittenPad = padded;
    _ref.read(cameraViewportProvider.notifier).update(padded);
  }

  /// Fires on every render tick while the camera is moving. Updates the HUD
  /// notifiers and the cluster ladder's busy latch every tick; the viewport
  /// cull only does real work ([_recomputeViewportBounds]) once the cheap
  /// [approximateLiveBounds] check says the last-written pad has been
  /// outrun — [MapEngineHandle.unprojectPoints] is synchronous but still not
  /// a hot-path call (mallocs native buffers per use), so this keeps it off
  /// the per-tick path.
  void _onPoseChanged() {
    final pose = _engine.pose;
    if (pose == null) return;
    _notePoseWritePhase('pose tick', _notedTickPhases);
    _location.maybeCentreOnUser();
    final previousPose = _lastObservedPose;
    _lastObservedPose = pose;
    // Only the settled->moving flip logs -- previousPose is the pose this
    // camera was resting at, so its diff against the new one is what
    // poisoned the settle. Null on the very first pose tick ever (nothing
    // to diff against yet).
    if (_cameraSettled && previousPose != null) {
      cameraLog.recordCameraBusy(
        prevLat: previousPose.lat,
        prevLng: previousPose.lng,
        prevZoom: previousPose.zoom,
        prevBearing: previousPose.bearing,
        prevPitch: previousPose.pitch,
        poseLat: pose.lat,
        poseLng: pose.lng,
        poseZoom: pose.zoom,
        poseBearing: pose.bearing,
        posePitch: pose.pitch,
        deltaLat: pose.lat - previousPose.lat,
        deltaLng: pose.lng - previousPose.lng,
        deltaZoom: pose.zoom - previousPose.zoom,
        deltaBearing: pose.bearing - previousPose.bearing,
        deltaPitch: pose.pitch - previousPose.pitch,
      );
    }
    _cameraSettled = false;
    _bearingNotifier.value = pose.bearing;
    _pitchNotifier.value = pose.pitch;
    _zoomNotifier.value = pose.zoom;
    final viewportSize = MediaQuery.of(_context).size;
    _distNotifier.value = cameraDistanceMetres(
      zoom: pose.zoom,
      latDeg: pose.lat,
      viewportHeightPx: viewportSize.height,
    );
    // Pauses the ladder drain for the gesture's duration (see
    // ClustersNotifier.markCameraBusy). Above the cull's early returns, so a
    // bin crossing swaps the display even before the next settle.
    _ref.read(clustersProvider.notifier).markCameraBusy();
    _evaluateClusterBin(zoom: pose.zoom, latDeg: pose.lat);

    // Which markers exist, re-decided during the move — above the cull's
    // early returns, which sit out every tick before the first settle. The
    // engine publishes view ahead of pose, so this is this tick's own quad;
    // an unmoved camera answers with the same instance and stops here.
    final view = _engine.view;
    if (view != null && !identical(view, _lastObservedView)) {
      _lastObservedView = view;
      _maybePublishLiveCamera(view, viewportSize);
    }

    final lastRegion = _lastRealRegion;
    if (lastRegion == null) return; // nothing to approximate from yet

    final live = approximateLiveBounds(lastRegion, _zoomAtFetch, (
      lat: pose.lat,
      lng: pose.lng,
    ), pose.zoom);
    final lastPad = _lastWrittenPad;
    if (lastPad != null) {
      final safeInner = padBounds(lastPad, -kCullTriggerMarginFraction);
      if (boundsContains(safeInner, live)) return; // still safely covered
    }
    _recomputeViewportBounds(viewportSize, pose.zoom);
  }

  // ── Camera controls ────────────────────────────────────────────────────────

  /// Tap-step for the pitch control — tilt only, bearing untouched. The
  /// stops [_pitchStops] steps through already top out at
  /// [kPitchGlyphMaxTiltDegrees]; the clamp is a defensive restatement of the
  /// app's own 60° pitch policy, not a correction.
  void cyclePitch() {
    final pose = _engine.pose;
    if (pose == null) return;
    _engine.setCamera(
      pitch: nextPitchStop(
        pose.pitch,
        stops: _pitchStops,
      ).clamp(0.0, kPitchGlyphMaxTiltDegrees),
      ease: _cameraEase,
    );
  }

  /// Tap-reset for the zoom control — zoom only, target untouched.
  void resetZoom() => _engine.setCamera(zoom: kMinZoom, ease: _cameraEase);

  /// Tap-reset for the compass control — bearing only, tilt untouched.
  void resetCompass() => _engine.setCamera(bearing: 0, ease: _cameraEase);

  /// Start value for the pitch hold. Partial writes leave unspecified fields
  /// untouched at the engine, so no target/zoom pinning is needed.
  double pitchHoldStart() => _engine.pose?.pitch ?? 0.0;

  /// Live camera write during a pitch hold-drag — instant (`ease: null`) for
  /// 1:1 feel.
  void onPitchDrag(double tilt) => _engine.setCamera(
    pitch: tilt.clamp(0.0, kPitchGlyphMaxTiltDegrees),
    ease: null,
  );

  /// Start value for the zoom hold — see [pitchHoldStart]'s doc on why no
  /// target pinning is needed here either.
  double zoomHoldStart() => _engine.pose?.zoom ?? kMinZoom;

  /// Live camera write during a zoom hold-drag, instant like [onPitchDrag].
  void onZoomDrag(double zoom) => _engine.setCamera(zoom: zoom, ease: null);

  /// Start value for the compass hold — see [pitchHoldStart]'s doc on why no
  /// target pinning is needed here either.
  double bearingHoldStart() => _engine.pose?.bearing ?? 0.0;

  /// Live camera write during a compass hold-drag. [bearing] is the engine's
  /// unbounded accumulated value (can exceed 0-360 in either direction);
  /// normalised before it reaches the camera write.
  void onCompassDrag(double bearing) =>
      _engine.setCamera(bearing: wrapDegrees(bearing), ease: null);
}
