import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter/scheduler.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/map_scene_renderer.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart'
    show
        emptyFc,
        featureCollection,
        hlInList,
        hlPrimary,
        viewQuadBandFeatures,
        viewQuadFeature;
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show quadFromCornerPairs;
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/utils/geo_utils.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/navigation/panel_region.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/widgets/hold_adjust_control.dart';
import 'package:geo_social/core/widgets/hold_adjust_engine.dart';
import '../../camera/photo_capture.dart';
import '../../posts/create_post_provider.dart';
import '../../posts/paged_posts_provider.dart';
import '../../posts/ui/post_card.dart';
import '../../posts/ui/post_compose_form.dart';
import '../../posts/ui/post_detail_panel.dart';
import '../camera_viewport_provider.dart';
import '../cluster_bin_provider.dart';
import './map_layer_style.dart';
import './marker_style.dart';
import 'package:geo_social/core/engines/map_render/camera_projection.dart';
import '../clusters_provider.dart';
import '../map_debug.dart';
import '../map_debug_readout.dart';
import '../preview_selection_provider.dart';
import '../view_quad_provider.dart';
import '../drill_ghosts_provider.dart';
import '../map_fetch_provider.dart';
import '../map_scene_provider.dart';
import '../map_director_provider.dart';
import '../map_focus_provider.dart';
import '../map_sort_provider.dart';
import '../patina_style_palette.dart';
import '../patina_vector_overlay_provider.dart';
import '../top_cluster.dart';
import './camera_control_glyphs.dart';
import './connector_elbow.dart';
import './connector_publish_sequencer.dart';
import './cluster_panel.dart';
import './filter_sheet.dart';
import './marker_frame_images.dart';
import './patina_vector_binding.dart';
import './symbol_order_probe.dart';
import '../../profile/ui/drafts_screen.dart';
import '../../profile/ui/edit_profile_screen.dart';
import '../../social/ui/friends_screen.dart';
import '../../profile/ui/recently_deleted_screen.dart';
import '../../social/ui/user_search_screen.dart';
import '../../social/ui/user_profile_screen.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/auth/ui/guest_gate.dart';

/// Margin between the pin-placement ring and the shorter screen edge, so the
/// 50 m circle fills most of the view with a little breathing room.
const _pinRingMarginPx = 24.0;

/// The debug capture's frozen view shape. Fill kept faint — the shape is
/// read against the markers standing on it, so it must not wash them out.
/// Tunable.
const kCaptureQuadColor = ui.Color(0xFF00E5FF);
const kCaptureQuadFillOpacity = 0.12;
const kCaptureQuadOutlineWidthPx = 2.0;

/// Every layer a marker is made of — the card, the connector running to its
/// ground point, and the dot at that point. Hidden as a set by the debug
/// marker toggle, since leaving any one of them drawn still obscures the
/// bands underneath.
const _kMarkerLayers = [
  kDotLayer,
  kConnectorLayer,
  kConnectorPointerLayer,
  kPreviewLayer,
  kTextMarkerLayer,
];

/// How many slices the debug view quad is cut into, and how strongly they
/// paint. Ten bands make each one a clean tenth of the quad's depth, so a
/// priority zone can be read straight off as a fraction. Tunable.
const kViewQuadBandCount = 10;
const kViewQuadBandOpacity = 0.45;

/// Opacity of a card whose cluster fell outside the last settle's view quad.
/// Debug instrumentation for sizing the box cull's over-render — low enough
/// to read as rejected at a glance, high enough to still be legible when the
/// capture freeze brings it into view. Tunable.
const kOffscreenMarkerOpacity = 0.3;

/// How long the invalid-drop "X" lingers on the map after a release outside
/// the ring.
const _invalidDropFlash = Duration(milliseconds: 800);

/// Breathing room around a drill's extent circle when the camera fits it, so
/// members at the edge of the spread aren't flush against the band edge.
/// Tunable.
const _kDrillFitPaddingFactor = 1.2;

/// Floor under the extent a drill fit frames to, acting as the effective zoom
/// clamp: a tiny or single-post cluster (extentMetres == 0) fits as though it
/// had this spread rather than slamming the camera to its closest zoom.
/// Tunable.
const _kDrillFitFloorMetres = 3.0;

/// Weight on the drill fit's pitch compensation, `log2(1/cos(tilt))` — a
/// pitched camera sees more ground than the top-down fit accounts for, so
/// the fit lands needlessly far out. At 1.0 the boost reaches a full zoom
/// level at 60° tilt; 0 disables it. Tunable.
const _kDrillFitPitchZoomFactor = 1.0;

/// How far past the visible region the viewport cull's pad extends, as a
/// fraction of the region's own span. Covers how far a fling travels before
/// idle fires, so only a fling past the pad shows a momentary edge. Tunable.
const kCullPadFraction = 0.25;

/// How far ahead, in seconds, the motion-aware pad leads the camera during a
/// gesture. Bigger means fewer edge gaps on a fling, at the cost of a larger
/// transient render set. Tunable.
const kLookaheadSeconds = 0.5;

/// Cap on the extrapolated lead box's area relative to the current box.
/// Zoom-out extrapolation grows the box exponentially with zoom rate, so
/// without a cap a hard pinch-out ships a huge transient set of the current
/// bin's clusters just before the bin switch replaces them. Tunable.
const kMaxLeadAreaFactor = 1.0;

/// The window, in milliseconds, cameraVelocity differences across. Endpoints
/// only, so raw per-frame jitter never reaches the pad. Tunable.
const kVelocityWindowMs = 100;

/// Pan speed, in metres per second, below which a gesture's pan component
/// counts as zero for leading. A stopped finger still reports a tiny sub-pixel
/// pan velocity that would send the lead box off in a meaningless direction.
/// Zoom leading ignores this floor. Tunable.
const kMinPanSpeedMetresPerSec = 0.5;

/// How far inside the last-written pad's edge, as a fraction of the pad's own
/// span, the approximated live view must stay before a re-cull fires. Absorbs
/// the live-box approximation's error, which ignores bearing/tilt. Tunable.
const kCullTriggerMarginFraction = 0.1;

// ── Pitch / compass hold-adjust ─────────────────────────────────────────────
// Feel tunables for the two camera hold-adjust controls (see
// core/widgets/hold_adjust_control.dart).

/// Shared precision-zone table: 0-120px pull = 1x, 120-220px = 0.5x, beyond =
/// fine 0.25x, measured from the press point. The 1x zone runs to 120 so it
/// covers a thumb resting just past the rail, which sits ~52px out. Tunable.
const _kHoldAdjustZones = [
  HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
  HoldAdjustZone(thresholdPx: 90, multiplier: 0.5, label: '0.5x'),
  HoldAdjustZone(thresholdPx: 180, multiplier: 0.25, label: '0.25x'),
  HoldAdjustZone(thresholdPx: 270, multiplier: 0.125, label: '0.125x'),
];

/// Pitch's full 0-60° range over ~120 logical px of drag at the 1x zone.
/// Tunable.
const _kPitchHoldSensitivity = 60.0 / 120.0;

/// One full turn over ~180 logical px of drag at the 1x zone. Tunable.
const _kBearingHoldSensitivity = 360.0 / 180.0;

/// Pitch ticks every 5°, majors every 20°, landing on 0/20/40/60 — the same
/// points as the hard stops. Tunable.
const _kPitchMinorTickValue = 5.0;
const _kPitchMajorTickValue = 20.0;

/// Bearing ticks every 15°, majors every 45° on the compass points, matching
/// the cardinal readout. Tunable.
const _kBearingMinorTickValue = 15.0;
const _kBearingMajorTickValue = 45.0;

final _pitchHoldConfig = HoldAdjustConfig(
  baseSensitivity: _kPitchHoldSensitivity,
  zones: _kHoldAdjustZones,
  range: const ClampedRange(0, 60),
  minorTickValue: _kPitchMinorTickValue,
  majorTickValue: _kPitchMajorTickValue,
);

final _compassHoldConfig = HoldAdjustConfig(
  baseSensitivity: _kBearingHoldSensitivity,
  zones: _kHoldAdjustZones,
  range: const UnboundedRange(),
  minorTickValue: _kBearingMinorTickValue,
  majorTickValue: _kBearingMajorTickValue,
);

// 8-point compass labels for the bearing readout (e.g. "NW 315°").
const _kCardinalPoints = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];

String _cardinalLabel(double bearingDeg) =>
    _kCardinalPoints[(bearingDeg / 45).round() % 8];

/// Radius in metres from [c]'s centroid to its farthest member, which is what
/// a drill fits the camera to. The farthest member is an extreme point and so
/// a hull vertex, making the max centroid-to-vertex distance exact. A
/// hull-less cell (1-2 members) falls back to [MarkerCluster.spread], where
/// the fit floor dominates anyway.
double _cellFitExtentMetres(MarkerCluster c) {
  if (c.hull.isEmpty) return c.spread;
  var maxMetres = 0.0;
  for (final v in c.hull) {
    final d = distanceMetres(c.centroid.lat, c.centroid.lng, v.lat, v.lng);
    if (d > maxMetres) maxMetres = d;
  }
  return maxMetres;
}

// Injectable seam so tests can supply a fixed location without a plugin.
typedef GetCurrentPositionFn = Future<Position> Function();

final getCurrentPositionProvider = Provider<GetCurrentPositionFn>(
  (ref) =>
      () => Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      ),
  name: 'getCurrentPosition',
);

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({
    super.key,
    this.onMapReadyForTest,
    this.onTestHooksReady,
    this.showUserLocation = true,
  });

  /// Test seam: called with the native controller the moment the map is
  /// created, so an integration test can drive the camera to fixed poses.
  /// Never set in production.
  @visibleForTesting
  final void Function(MapLibreMapController controller)? onMapReadyForTest;

  /// Test seam: called once with a [MapScreenTestHooks] bound to this screen's
  /// state, alongside [onMapReadyForTest], so an integration test can drive a
  /// drill programmatically rather than through native-map hit-testing. Never
  /// set in production.
  @visibleForTesting
  final void Function(MapScreenTestHooks hooks)? onTestHooksReady;

  /// Test seam: set false to suppress the user-location layer and its native
  /// permission request, so a screenshot run needs no location grant and no
  /// system dialog appears over the map. Always true in production.
  @visibleForTesting
  final bool showUserLocation;

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen>
    with WidgetsBindingObserver {
  MapLibreMapController? _controller;
  bool _styleLoaded = false;
  MapSceneRenderer? _renderer;

  /// Debug capture. While held, the marker scene stops being applied, so the
  /// map keeps exactly the markers it had at the moment of capture and the
  /// frozen view quad can be inspected from any camera position. Clustering,
  /// selection and fetching all keep running underneath — the freeze is at
  /// the renderer so nothing debug-only reaches the providers.
  bool _captureFrozen = false;

  /// Whether the view quad's band slices are drawn. Off by default — they
  /// cover the ground the markers stand on, so they're for reading pitch
  /// against, not for leaving on.
  bool _bandsShown = false;

  /// Whether the whole marker stack is hidden, so the bands underneath can be
  /// read without cards standing on them.
  bool _markersHidden = false;

  /// Whether the symbol-order tie-break probe (see `symbol_order_probe.dart`)
  /// is publishing its grid.
  bool _orderProbeActive = false;
  // Republished on a timer while active (the rewrite-stability half of the
  // experiment) and again after any style reload, which wipes custom
  // sources.
  Map<String, dynamic>? _orderProbeCollection;
  Timer? _orderProbeTimer;
  PatinaVectorBinding? _patinaVectorBinding;
  // Composed once and reused across every style (re)load — none of its
  // inputs change at runtime, only the registration calls need repeating.
  Future<MarkerFrameImageSet>? _markerFrameImagesFuture;

  // ── Predict-and-pad culling ────────────────────────────────────────────────
  // Ring buffer of recent camera samples, trimmed to kVelocityWindowMs on
  // every move — cameraVelocity differences its oldest and newest entries.
  final List<CameraSample> _cameraSamples = [];
  // The last accurate getVisibleRegion() box and the zoom it was fetched at
  // — the live-box approximation's baseline. Null until the first camera
  // idle, mirroring cameraViewportProvider's own null-until-first-idle state.
  ViewportBounds? _lastRealRegion;
  double _zoomAtFetch = kInitialZoom;
  // The last bounds actually written to cameraViewportProvider — the
  // re-cull gate compares the approximated live box against this.
  ViewportBounds? _lastWrittenPad;
  // Guards against a second re-cull's getVisibleRegion firing while one from
  // an earlier move is still in flight (onCameraMove fires every frame).
  bool _recullInFlight = false;

  // Camera tilt in degrees — the debug HUD text and PitchGlyph's live shape
  // both read this directly (raw, no transform needed).
  final _pitchNotifier = ValueNotifier<double>(0.0);
  // Debug HUD only — the physical camera distance (cameraDistanceMetres),
  // not the cluster bin model's effectiveDistanceMetres.
  final _distNotifier = ValueNotifier<double>(0.0);
  // Camera bearing in degrees — CompassGlyph negates it itself (rotating the
  // needle by -bearing keeps it pointing at true north), so this stays raw.
  final _bearingNotifier = ValueNotifier<double>(0.0);
  bool _hasCentredOnUser = false;

  // True while the FAB is awaiting a one-shot location fix.
  bool _fabLoading = false;

  // ── Pin placement (pixel space) ──────────────────────────────────────────────
  // The pin, ring and invalid-drop marker are pixel overlays during placement.
  // lat/lng is derived only at commit/save — never per drag frame.
  final _pinOffset = ValueNotifier<Offset>(Offset.zero);
  final _invalidDrop = ValueNotifier<Offset?>(null);
  Timer? _invalidDropTimer;
  double _ringRadiusPx = 0;
  double _placementZoom = kInitialZoom;
  Offset _lastValidOffset = Offset.zero;
  bool _dragging = false;
  bool _placed = false;
  // Anchor frozen at FAB-tap time; only MapScreen reads it (via _pinLatLng).
  double _anchorLat = 0;
  double _anchorLng = 0;
  // Bearing the placement camera was set to, captured once in _beginPlacement
  // so the camera call and _pinLatLng() can't diverge on it.
  double _placementBearing = 0;
  CameraPosition? _preCaptureCamera;
  // Pitch/bearing snapshotted when a cluster panel opens (drill-in is always
  // birdseye), restored on close. Position/zoom are left as the panel leaves
  // them — cluster panels "stay" on close, only the viewing angle reverts.
  CameraPosition? _preClusterCamera;

  // ── Panel sheet ────────────────────────────────────────────────────────────

  final _sheetController = DraggableScrollableController();
  double _lastAppliedInsetBottom = 0;

  // The insets actually applied to the controller. The camera centres on the
  // middle of the inset-reduced area, so a projection that ignores them is
  // offset by half the panel height.
  EdgeInsets _appliedContentInsets = EdgeInsets.zero;

  // Routes every connector source write through a sequence number so a
  // write superseded before it lands (a hide racing a publish, or the
  // reverse) can't clobber a newer one — see ConnectorPublishSequencer.
  late final ConnectorPublishSequencer _connectorSequencer;

  // True once the camera has settled from its last move — default true
  // since nothing has moved it yet, so the style-loaded/selection-ready
  // publish (see _onStyleLoaded) isn't held hostage to an idle event that
  // may never come before the user's first gesture.
  bool _cameraSettled = true;

  // Counts concurrently active camera holds (compass/pitch hold-adjust, and
  // any future control reporting into the same latch). A hold's own
  // moveCamera writes each fire a native idle, so raw idle alone can't mean
  // settled while one is active — see _connectorsSettled.
  int _activeCameraHolds = 0;

  // Guards the one-time style-loaded + selection-ready publish (see
  // _onStyleLoaded and the previewSelectionProvider listener in build()) so
  // it never fires twice — every ordinary publish thereafter goes through
  // the ongoing idle/selection triggers instead.
  bool _firstConnectorsPublished = false;

  /// The single settled condition every connector trigger reads: native idle
  /// alone overcounts while a hold-adjust drag is mid-gesture, since each
  /// tick's programmatic move fires its own idle.
  bool get _connectorsSettled => _cameraSettled && _activeCameraHolds == 0;

  // ── Map lifecycle ──────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _connectorSequencer = ConnectorPublishSequencer(
      write: _writeConnectorSource,
      onLanded: _onLanded,
    );
    _sheetController.addListener(_onSheetSizeChanged);
    WidgetsBinding.instance.addObserver(this);
    if (settleProfiler.enabled) {
      SchedulerBinding.instance.addTimingsCallback(_recordFrameTimings);
    }
  }

  @override
  void dispose() {
    if (settleProfiler.enabled) {
      SchedulerBinding.instance.removeTimingsCallback(_recordFrameTimings);
    }
    WidgetsBinding.instance.removeObserver(this);
    _sheetController.dispose();
    _pitchNotifier.dispose();
    _distNotifier.dispose();
    _bearingNotifier.dispose();
    _pinOffset.dispose();
    _invalidDrop.dispose();
    _invalidDropTimer?.cancel();
    _connectorTimer?.cancel();
    _orderProbeTimer?.cancel();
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

  /// Shrinks the vector patina pipeline's geometry cache under system memory
  /// pressure.
  @override
  void didHaveMemoryPressure() {
    ref.read(patinaVectorOverlayProvider.notifier).onMemoryPressure();
  }

  /// Defers [write] to end-of-frame unless the scheduler is already idle. The
  /// sheet controller notifies during layout whenever a panel push/pop/replace
  /// gives the sheet a new initial size, and provider writes are illegal
  /// mid-build.
  void _writeOutsideBuild(VoidCallback write) {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      write();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) write();
    });
  }

  void _onSheetSizeChanged() {
    if (!_sheetController.isAttached) return;
    final size = _sheetController.size;
    const epsilon = 0.003;

    if (size < epsilon) {
      _writeOutsideBuild(
        () => ref.read(panelStackProvider.notifier).collapse(),
      );
      return;
    }

    final stack = ref.read(panelStackProvider);
    if (stack.isEmpty) return;
    for (final d in stack.last.supportedDetents) {
      final fraction = _fractionFor(d, stack.last);
      if ((size - fraction).abs() < epsilon) {
        // A detent change re-centres and refits the zoom for the new band, as
        // if the entry had opened at this detent. Settling back onto the
        // current detent only re-applies insets, so a jiggle never animates
        // the camera.
        final detentChanged = ref.read(panelDetentProvider) != d;
        _writeOutsideBuild(
          () => ref.read(panelDetentProvider.notifier).settle(d),
        );
        if (detentChanged) {
          _reframeToFocal(fraction);
        } else {
          _applyPanelInsets(fraction);
        }
        break;
      }
    }
  }

  void _applyPanelInsets(double fraction) {
    final bottom = MediaQuery.of(context).size.height * fraction;
    if ((bottom - _lastAppliedInsetBottom).abs() < 1.0) return;
    _lastAppliedInsetBottom = bottom;
    _appliedContentInsets = EdgeInsets.only(
      top: MediaQuery.of(context).padding.top,
      bottom: bottom,
    );
    _controller?.updateContentInsets(_appliedContentInsets);
  }

  /// The single source of a detent's sheet fraction, so the sheet's snap sizes
  /// and the settle-detection loop can't disagree about what a detent means
  /// for a given entry. Defers to [PanelUxPolicy.fractionFor] except for a
  /// [PostDetailEntry] at medium, whose fraction is mode-dependent: content
  /// mode keeps the dynamic window (see [_contentFractionForEntry]), regular
  /// mode takes the policy's flat one.
  double _fractionFor(PanelDetent d, PanelEntry? top) {
    final policy = ref.read(panelUxPolicyProvider);
    if (d == PanelDetent.medium && top is PostDetailEntry) {
      final mode = ref.read(postDetailModeProvider(pagingSessionFor(top)));
      if (mode == PostDetailMode.content) {
        return _contentFractionForEntry(
          top,
          policy: policy,
          screenWidth: MediaQuery.of(context).size.width,
          screenHeight: MediaQuery.of(context).size.height,
        );
      }
    }
    return policy.fractionFor(d);
  }

  /// The content-mode sheet fraction for [entry]. A photo takes the
  /// width-derived window; a text post takes its measured body height
  /// (attribution row and padding included), clamped between the policy's text
  /// floor and that photo window, so it never opens taller than a photo would.
  /// Returns the floor while the post body is still unresolved and no height
  /// can be measured.
  double _contentFractionForEntry(
    PostDetailEntry entry, {
    required PanelUxPolicy policy,
    required double screenWidth,
    required double screenHeight,
  }) {
    final photoFraction = screenWidth * policy.contentAspect / screenHeight;
    if (entry.hasPhoto) return photoFraction;

    final loaded = ref.read(pagedPostsProvider).value;
    final post = loaded?.posts.where((p) => p.id == entry.postId).firstOrNull;
    if (post == null) return policy.contentTextMinFraction;

    final style =
        Theme.of(context).textTheme.bodyLarge ?? kContentTextFallbackStyle;
    return contentTextFraction(
      body: post.body,
      style: style,
      screenWidth: screenWidth,
      screenHeight: screenHeight,
      policy: policy,
      photoFraction: photoFraction,
    );
  }

  double _fractionForCurrentDetent() {
    final stack = ref.read(panelStackProvider);
    return _fractionFor(
      ref.read(panelDetentProvider),
      stack.isEmpty ? null : stack.last,
    );
  }

  Widget _buildDraggablePanel(PanelEntry top) {
    final policy = ref.read(panelUxPolicyProvider);
    final screenHeight = MediaQuery.of(context).size.height;
    double fractionOf(PanelDetent d) => _fractionFor(d, top);

    final remembered = ref.read(panelDetentProvider);
    final initialDetent = top.honoursRememberedDetent
        ? policy.clampDetent(remembered, top.supportedDetents)
        : top.initialDetent;

    final snapSizes = top.supportedDetents
        .where((d) => d != top.supportedDetents.last)
        .map(fractionOf)
        .toList();

    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: fractionOf(initialDetent),
      minChildSize: 0.0,
      maxChildSize: fractionOf(top.supportedDetents.last),
      snap: true,
      snapSizes: snapSizes,
      builder: (context, scrollController) => LayoutBuilder(
        builder: (context, constraints) {
          // Below its smallest supported detent the sheet is mid-dismissal, so
          // content holds that detent's layout and clips rather than shrinking
          // further, keeping fixed-height rows (comment input, load-more
          // footer) from overflowing during collapse. A no-op at or above the
          // floor. The floor is the entry's own smallest detent, not a global
          // one, since forcing post detail's content detent up to medium would
          // clip the photo's floating chrome.
          final floorPx = fractionOf(top.supportedDetents.first) * screenHeight;
          final height = max(constraints.maxHeight, floorPx);
          return ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: 0,
              maxHeight: height,
              child: SizedBox(
                height: height,
                child: PanelRegion(
                  scrollController: scrollController,
                  builder: _panelEntry,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _onMapCreated(MapLibreMapController controller) {
    _controller = controller;
    _renderer = MapSceneRenderer(
      _ControllerGeoJsonSink(controller),
      hullRingStepFraction: kMapLayerStyle.clusterHullRingStepFraction,
      hullRingOuterColor: kMapLayerStyle.clusterHullRingOuterColor,
      hullRingInnerColor: kMapLayerStyle.clusterHullRingInnerColor,
      hullRingSpanBands: kMapLayerStyle.clusterHullRingSpanBands,
    );
    _patinaVectorBinding = PatinaVectorBinding(
      readPublished: () => ref.read(patinaVectorOverlayProvider),
    );
    controller.onFeatureTapped.add(_onFeatureTapped);
    widget.onMapReadyForTest?.call(controller);
    widget.onTestHooksReady?.call(
      MapScreenTestHooks(
        ref,
        _pushDrillEntry,
        _transferDrillRoot,
        _settleTopToMedium,
      ),
    );
  }

  /// Jumps the top panel entry to its medium detent; [_animateAndSettle] is
  /// the interactive counterpart. Jumps rather than animates because callers
  /// run inside `tester.runAsync`, where frames aren't pumped and an awaited
  /// Ticker-driven `animateTo` would never advance. The camera reframe is
  /// native, so it runs either way.
  Future<void> _settleTopToMedium() async {
    final stack = ref.read(panelStackProvider);
    if (stack.isEmpty) return;
    final fraction = _fractionFor(PanelDetent.medium, stack.last);
    if (_sheetController.isAttached) {
      _sheetController.jumpTo(fraction);
    }
    ref.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
    _reframeToFocal(fraction);
  }

  void _onFeatureTapped(
    Point<double> point,
    LatLng coords,
    String id,
    String layerId,
    dynamic annotation,
  ) {
    if (ref.read(createPostProvider).active) return;

    if (layerId == kClustersLayer || layerId == kClusterHullLayer) {
      final cluster = ref
          .read(clustersProvider)
          .where((c) => c.seed.id == id)
          .firstOrNull;
      final pos = ref.read(locationProvider).value;
      if (cluster == null || pos == null) return;
      _pushDrillEntry(
        ClusterEntry(
          seedId: cluster.seed.id,
          memberIds: cluster.memberIds,
          lat: pos.latitude,
          lng: pos.longitude,
          seedLat: cluster.seed.lat,
          seedLng: cluster.seed.lng,
          centroidLat: cluster.centroid.lat,
          centroidLng: cluster.centroid.lng,
          extentMetres: _cellFitExtentMetres(cluster),
        ),
      );
      // A lone post (single-member cluster) opens straight into detail, with
      // the one-item list beneath it — back lands on the list, X collapses
      // the whole stack, one consistent model regardless of cluster size.
      if (cluster.memberIds.length == 1) {
        ref
            .read(panelStackProvider.notifier)
            .push(
              PostDetailEntry(
                postId: cluster.memberIds.single,
                siblingIds: cluster.memberIds,
                lat: cluster.seed.lat,
                lng: cluster.seed.lng,
                // A single-member cluster's seed *is* the lone post.
                hasPhoto: cluster.seed.imageKey != null,
              ),
            );
      }
    } else if (layerId == kGhostClustersLayer ||
        layerId == kGhostClusterHullLayer) {
      final levels = ref.read(drillGhostsProvider);
      if (levels.isEmpty) return;
      final ghost = levels.last.clusters
          .where((c) => c.seed.id == id)
          .firstOrNull;
      final pos = ref.read(locationProvider).value;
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
          extentMetres: _cellFitExtentMetres(ghost),
        ),
      );
    }
  }

  /// Captures the ghost level and pushes [entry] as one unit, capture first —
  /// see [DrillGhostsNotifier] for why the capture can't be reactive. Repeats
  /// [PanelStackNotifier.push]'s re-push guard up front: a subdivision cluster
  /// often carries the drilled seed's own id, so re-tapping it would no-op the
  /// push while the capture still landed, leaving a ghost level with no owning
  /// [ClusterEntry] that the count-based shrink can't reconcile.
  void _pushDrillEntry(ClusterEntry entry) {
    final stack = ref.read(panelStackProvider);
    if (stack.isNotEmpty && stack.last == entry) return;
    ref
        .read(drillGhostsProvider.notifier)
        .pushLevel(ref.read(clustersProvider), excludingSeedId: entry.seedId);
    ref.read(panelStackProvider.notifier).push(entry);
  }

  /// Ghost-tap drill-root transfer: retargets the ghost stack, then swaps the
  /// panel stack's drill root, in [_pushDrillEntry]'s capture-then-mutate
  /// order. Repeats [PanelStackNotifier.replaceDrillRoot]'s decline guard up
  /// front, since a replacement declining after the retarget ran would desync
  /// the exclusion from the actual root. Pans the camera itself:
  /// replaceDrillRoot leaves stack length unchanged, so [build]'s length-keyed
  /// focus listener never fires for it.
  void _transferDrillRoot(ClusterEntry entry) {
    final stack = ref.read(panelStackProvider);
    final rootIndex = stack.lastIndexWhere((e) => e is ClusterEntry);
    if (rootIndex == -1 || stack[rootIndex] == entry) return;
    ref.read(drillGhostsProvider.notifier).retarget(entry.seedId);
    ref.read(panelStackProvider.notifier).replaceDrillRoot(entry);
    ref
        .read(mapFocusProvider.notifier)
        .centreOnPosition(
          entry.centroidLat ?? entry.seedLat,
          entry.centroidLng ?? entry.seedLng,
          extentMetres: entry.extentMetres,
        );
  }

  /// A tap on bare map, routed through the director's tap policy: compose
  /// returns to pin placement, a surface whose gestures aren't live at this
  /// detent treats it as a yield bid, a drilled cluster drills out one level,
  /// and everything else is a no-op.
  void _onMapTap(Point<double> point, LatLng coords) {
    switch (ref.read(mapDirectorProvider).tapPolicy.onEmptyMap) {
      case EmptyMapTap.adjustPin:
        _onAdjustPin();
      case EmptyMapTap.yieldDetent:
        _onMapTapYield();
      case EmptyMapTap.drillOut:
        ref.read(panelStackProvider.notifier).pop();
      case EmptyMapTap.none:
        break;
    }
  }

  /// Steps the sheet down to the policy's landing detent and hands the map
  /// back, rather than ignoring the tap. Re-derives the top entry and detent
  /// instead of trusting the tap policy snapshot, since the handler can fire
  /// after a stack or detent change invalidates it.
  Future<void> _onMapTapYield() async {
    final stack = ref.read(panelStackProvider);
    if (stack.isEmpty) return;
    final top = stack.last;
    final policy = ref.read(panelUxPolicyProvider);
    final detent = ref.read(panelDetentProvider);
    final rawTarget = policy.mapTapYield(top.anchorMode, detent);
    if (rawTarget == null) return;
    // The policy's yield target is a cross-surface constant a narrow-detent
    // entry may not support, so it clamps to the nearest supported detent
    // below.
    final target = policy.clampDetent(rawTarget, top.supportedDetents);

    await _animateAndSettle(target, top);
  }

  /// Moves the sheet to [target] for every programmatic path (yield, push,
  /// paging-at-content, a detent request), awaiting the sheet's own animation
  /// before flipping panelDetentProvider.
  ///
  /// The order matters: PostCard reads panelDetentProvider to choose between
  /// two structurally different ListViews, and settling first swaps that
  /// structure out from under the sheet's controller mid-animation, stalling
  /// `DraggableScrollableController.animateTo`.
  Future<void> _animateAndSettle(PanelDetent target, PanelEntry top) async {
    final fraction = _fractionFor(target, top);
    if (_sheetController.isAttached) {
      await _sheetController.animateTo(
        fraction,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
    if (!mounted) return;
    ref.read(panelDetentProvider.notifier).settle(target);
    _reframeToFocal(fraction);
  }

  /// Reapplies panel insets for the given band, then re-centres on the
  /// director's focal point so the camera stays framed after the band changes.
  /// A focal carrying an extent (a cluster drill) also fits the zoom to its
  /// spread — see [_drillFitZoom].
  void _reframeToFocal(double fraction) {
    _applyPanelInsets(fraction);
    final director = ref.read(mapDirectorProvider);
    final lat = director.focalLat;
    final lng = director.focalLng;
    if (lat == null || lng == null) return;
    final extent = director.focalExtentMetres;
    if (extent == null) {
      _controller?.animateCamera(CameraUpdate.newLatLng(LatLng(lat, lng)));
      return;
    }
    _controller?.animateCamera(
      CameraUpdate.newLatLngZoom(
        LatLng(lat, lng),
        _drillFitZoom(extent, lat, fraction),
      ),
    );
  }

  /// The zoom at which a circle of [extentMetres] radius around [latDeg],
  /// padded by [_kDrillFitPaddingFactor], fills the smaller dimension of the
  /// band left visible above the panel at [bottomFraction], putting a drilled
  /// cluster's whole spread on screen. Frames via [zoomForPixelRadius],
  /// calibrated against the pin-placement ring, rather than the cluster-bin
  /// model's separately calibrated metresPerPixel.
  double _drillFitZoom(
    double extentMetres,
    double latDeg,
    double bottomFraction,
  ) {
    final size = MediaQuery.of(context).size;
    final topInset = MediaQuery.of(context).padding.top;
    final bandHeightPx = size.height - topInset - size.height * bottomFraction;
    final availableRadiusPx = min(size.width, bandHeightPx) / 2;
    final framedMetres =
        max(extentMetres, _kDrillFitFloorMetres) * _kDrillFitPaddingFactor;
    // The pixel-radius fit assumes a top-down view; compensate for the extra
    // ground a pitched camera covers (see _kDrillFitPitchZoomFactor).
    final tiltDeg = _controller?.cameraPosition?.tilt ?? 0.0;
    final pitchBoost =
        _kDrillFitPitchZoomFactor * (log(1 / cos(tiltDeg * pi / 180)) / ln2);
    return (zoomForPixelRadius(framedMetres, availableRadiusPx, latDeg) +
            pitchBoost)
        .clamp(kMinZoom, kMaxZoom);
  }

  /// The `hl` highlight ramp as a layer-property expression. Shared by the
  /// hull outline and the hull-less fallback circle so a highlight reads the
  /// same however a cell happens to be drawn.
  List<dynamic> _highlightColorMatch() => [
    Expressions.match,
    [Expressions.get, 'hl'],
    hlPrimary,
    markerColorHex(kMapLayerStyle.clusterPrimaryColor),
    hlInList,
    markerColorHex(kMapLayerStyle.clusterInListColor),
    markerColorHex(kMapLayerStyle.clusterDefaultColor),
  ];

  /// Crisp at the outermost band, blurred at the innermost, over whichever
  /// property carries this feature's position in its cell's band run.
  List<dynamic> _ringBlurExpression(String fracProperty) => [
    Expressions.interpolate,
    ['linear'],
    [Expressions.get, fracProperty],
    0,
    0,
    1,
    kMapLayerStyle.clusterHullRingMaxBlurPx,
  ];

  /// Fades a card whose cluster the camera cannot see, per the `offscreen`
  /// property every card feature carries.
  ///
  /// Debug instrumentation, and only observable under the capture freeze —
  /// an off-screen marker is off screen. Set once at layer creation rather
  /// than written per settle: `setLayerProperties` nulls every property it
  /// isn't given, so a runtime opacity write would have to restate the whole
  /// layer.
  static const List<dynamic> _offscreenOpacityExpression = [
    'case',
    [Expressions.get, 'offscreen'],
    kOffscreenMarkerOpacity,
    1.0,
  ];

  Future<void> _onStyleLoaded() async {
    final c = _controller;
    if (c == null) return;

    try {
      // Registration only — no layer references these yet, so this is a
      // no-op on what's actually drawn.
      final markerFrameImages = await (_markerFrameImagesFuture ??=
          composeMarkerFrameImages(
            scale: MediaQuery.of(context).devicePixelRatio,
          ));
      for (final image in markerFrameImageList(markerFrameImages)) {
        await c.addImage(image.name, image.bytes, image.sdf);
      }
      // The connector's shared library: a corner per turn radius, the pointer,
      // and a strip per length bucket — registered once here rather than
      // composed per marker per settle.
      for (final image in await composeConnectorImageSet(
        scale: _connectorImageScale,
      )) {
        await c.addImage(image.name, image.bytes, image.sdf);
      }

      const empty = <String, dynamic>{
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      };

      await c.addGeoJsonSource(kFarSource, empty);
      // Invisible by design, not dead: this is (a) the far-cell tap target
      // (interaction stays on, radius kept at a real tap-target size) and
      // (b) the belowLayerId anchor every patina shard layer slots under —
      // the patina shards are the far-cell visual.
      await c.addCircleLayer(
        kFarSource,
        kFarLayer,
        const CircleLayerProperties(
          circleRadius: 16,
          circleOpacity: 0,
          circleStrokeWidth: 0,
        ),
      );

      await c.addGeoJsonSource(kGhostClusterHullSource, empty);
      // Style paint order follows call order, so adding both ghost layers
      // before both live ones keeps the whole ghost stratum underneath. The
      // fill is interactive (a tap transfers the drill root); the outline is
      // flat neutral, since ghosts carry no `hl` to match a highlight on.
      await c.addFillLayer(
        kGhostClusterHullSource,
        kGhostClusterHullLayer,
        FillLayerProperties(
          fillColor: markerColorHex(kMapLayerStyle.ghostHullFillColor),
          fillOpacity: kMapLayerStyle.ghostHullFillOpacity,
        ),
      );
      await c.addLineLayer(
        kGhostClusterHullSource,
        kGhostClusterHullOutlineLayer,
        LineLayerProperties(
          lineColor: markerColorHex(kMapLayerStyle.ghostHullOutlineColor),
          lineWidth: kMapLayerStyle.ghostHullOutlineWidthPx,
        ),
        enableInteraction: false,
      );

      await c.addGeoJsonSource(kGhostClustersSource, empty);
      // The scoped-out context a drill leaves visible, painting under the live
      // clusters layer. Interactive — a tap transfers the drill root — but the
      // plugin resolves a tap to the single topmost interactive layer, so an
      // overlapping tap reaches the live layer only.
      await c.addCircleLayer(
        kGhostClustersSource,
        kGhostClustersLayer,
        CircleLayerProperties(
          circleRadius: clusterRadiusExpression(),
          circleColor: markerColorHex(kMapLayerStyle.ghostCircleColor),
          circleOpacity: kMapLayerStyle.ghostCircleOpacity,
          circlePitchAlignment: 'map',
          circlePitchScale: 'map',
        ),
        // Fallback-only: a hulled ghost cell's tap target is its hull fill,
        // not this circle (mirrors kClustersLayer's own filter below).
        filter: [
          '!',
          ['get', 'hulled'],
        ],
      );

      await c.addGeoJsonSource(kClusterHullSource, empty);
      // Added before kClustersLayer so both hull layers paint below it, with
      // each marker on top of its own hull fill.
      // The source carries the cell's own ring plus a shrunk copy per count
      // band, so the fill and outline take only the unbanded one — a fill per
      // ring would stack its own opacity on the same footprint.
      const cellOnly = [
        '!',
        ['has', 'ring'],
      ];
      // await c.addFillLayer(
      //   kClusterHullSource,
      //   kClusterHullLayer,
      //   FillLayerProperties(
      //     fillColor: markerColorHex(kMapLayerStyle.clusterHullFillColor),
      //     fillOpacity: kMapLayerStyle.clusterHullFillOpacity,
      //   ),
      //   filter: cellOnly,
      // );

      // A hard outline over the translucent fill, coloured like the circle so
      // the in-list/primary highlight survives on hulled cells.
      await c.addLineLayer(
        kClusterHullSource,
        kClusterHullOutlineLayer,
        LineLayerProperties(
          lineWidth: kMapLayerStyle.clusterHullOutlineWidthPx,
          lineColor: [Expressions.get, 'ringColor'],
          lineOpacity: kMapLayerStyle.clusterHullOutlineOpacity,
        ),
        filter: cellOnly,
        enableInteraction: false,
      );

      // The inner rings, one per power of ten the cell's count reaches. Their
      // inset is baked into the geometry, so this layer only paints.
      await c.addLineLayer(
        kClusterHullSource,
        kClusterHullRingOutlineLayer,
        LineLayerProperties(
          lineWidth: kMapLayerStyle.clusterHullRingWidthPx,
          lineColor: ['get', 'ringColor'],
          lineOpacity: kMapLayerStyle.clusterHullRingOpacity,
        ),
        filter: ['has', 'ring'],
        enableInteraction: false,
      );
      await c.addFillLayer(
        kClusterHullSource,
        kClusterHullRingLayer,
        FillLayerProperties(
          fillColor: ['get', 'ringColor'],
          fillOpacity: [
            Expressions.interpolate,
            ['linear'],
            [Expressions.get, 'ring_frac'],
            0,
            kMapLayerStyle.clusterHullFillOpacity,
            1,
            0.04,
          ],
        ),
        filter: ['has', 'ring'],
        enableInteraction: false,
      );

      await c.addGeoJsonSource(kClustersSource, empty);
      // Smooth GPU circles laid flat on the map plane (pitch-alignment: map),
      // so they foreshorten with tilt instead of billboarding at the camera.
      await c.addCircleLayer(
        kClustersSource,
        kClustersLayer,
        CircleLayerProperties(
          circleRadius: clusterRadiusExpression(),
          circleColor: markerColorHex(kMapLayerStyle.clusterHullFillColor),
          circlePitchAlignment: 'map',
          circlePitchScale: 'map',
          circleStrokeWidth: kMapLayerStyle.clusterHullOutlineWidthPx,
          circleStrokeColor: _highlightColorMatch(),
          circleOpacity: kMapLayerStyle.clusterHullFillOpacity,
        ),
        // Fallback-only: a hulled cell's tap target and paint are its hull
        // fill (kClusterHullLayer), not this circle.
        filter: [
          '!',
          ['get', 'hulled'],
        ],
      );

      // The hull's rings as circles. Each band's scale rides on the feature,
      // so a layer only multiplies the base radius by it; a band the cell
      // never reached has no property, which is the filter.
      for (
        var band = 1;
        band <= kMapLayerStyle.clusterHullRingCircleBands;
        band++
      ) {
        await c.addCircleLayer(
          kClustersSource,
          clusterCircleRingLayer(band),
          CircleLayerProperties(
            circleRadius: clusterRingRadiusExpression('ringScale$band'),
            circleOpacity: 0,
            circleStrokeWidth: kMapLayerStyle.clusterHullRingWidthPx,
            circleStrokeColor: [Expressions.get, 'ringColor\$band'],
            circleStrokeOpacity: kMapLayerStyle.clusterHullRingOpacity,
            circleBlur: _ringBlurExpression('ringFrac$band'),
            circlePitchAlignment: 'map',
            circlePitchScale: 'map',
          ),
          filter: ['has', 'ringScale$band'],
          enableInteraction: false,
        );
      }

      await c.addSymbolLayer(
        kClustersSource,
        'clusters-count-layer',
        SymbolLayerProperties(
          textField: [Expressions.get, 'count'],
          textSize: kMapLayerStyle.clusterLabelSizePx,
          textColor: markerColorHex(kMapLayerStyle.clusterLabelColor),
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        filter: ['has', 'count'],
        enableInteraction: false,
      );
      await c.addSymbolLayer(
        kClustersSource,
        'clusters-type-layer',
        SymbolLayerProperties(
          textField: [
            Expressions.match,
            [Expressions.get, 'postType'],
            'text_only',
            'T',
            'camera',
            'C',
            'album',
            'A',
            '',
          ],
          textSize: kMapLayerStyle.clusterLabelSizePx,
          textColor: markerColorHex(kMapLayerStyle.clusterLabelColor),
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        filter: [
          '!',
          ['has', 'count'],
        ],
        enableInteraction: false,
      );

      await c.addGeoJsonSource(kDotSource, empty);
      await c.addCircleLayer(
        kDotSource,
        kDotLayer,
        CircleLayerProperties(
          circleRadius: kMapLayerStyle.groundDotRadiusPx,
          circleColor: markerColorHex(kMapLayerStyle.groundDotColor),
          circlePitchAlignment: 'map',
          circlePitchScale: 'map',
        ),
        enableInteraction: false,
      );

      await c.addGeoJsonSource(kConnectorSource, empty);
      // Connector pieces, added below the card layers so a connector always
      // passes behind the marker it belongs to. Each feature is anchored at
      // its seed and placed by its own iconOffset; symbolSortKey is the
      // marker's screen depth and is shared across its pieces, so a whole
      // connector sorts as one unit rather than fragmenting against another
      // marker's. symbolZOrder is left at its default, which defers to the
      // sort key when one is present.
      await c.addSymbolLayer(
        kConnectorSource,
        kConnectorLayer,
        _connectorLayerProperties(),
        filter: [
          '!=',
          [Expressions.get, 'piece'],
          'pointer',
        ],
        enableInteraction: false,
      );

      // The pointer sits on its own layer so it can carry the card's float as an
      // unscaled screen-space translate, exactly as the card layers do, while
      // the pieces below keep their own coordinates and no translate at all.
      // One source feeds both, split by the feature's own `piece` property.
      await c.addSymbolLayer(
        kConnectorSource,
        kConnectorPointerLayer,
        _connectorPointerLayerProperties(),
        filter: [
          '==',
          [Expressions.get, 'piece'],
          'pointer',
        ],
        enableInteraction: false,
      );

      await c.addGeoJsonSource(kPreviewSource, empty);
      // Above every cluster layer, so the composed bitmap always wins the
      // paint order over the plain circle/hull it floats above.
      // iconRotationAlignment/iconPitchAlignment are pinned to viewport
      // (rather than left at auto) so previews billboard toward the camera
      // at any bearing or pitch; iconSize 1 renders the bitmap at its own
      // pixel size — constant screen size across top-down zoom.
      // iconAllowOverlap is on: MapLibre's collision handling would
      // otherwise silently drop overlapping previews, hiding field density.
      await c.addSymbolLayer(
        kPreviewSource,
        kPreviewLayer,
        SymbolLayerProperties(
          iconImage: [Expressions.get, 'iconImage'],
          iconSize: 1,
          iconAnchor: 'bottom',
          // Floats the card off its ground point, leaving room for the
          // connector to run between them. A translate rather than an offset:
          // translate lands in screen space after projection, where an offset is
          // applied before it and so is stretched under pitch — which would move
          // the frame off the distance above its ground point that the
          // connector geometry is solved against. Padding the image instead
          // would cost resident memory for the session.
          iconTranslate: [0, -kMarkerStyle.cardFloatPx],
          iconTranslateAnchor: 'viewport',
          iconRotationAlignment: 'viewport',
          iconPitchAlignment: 'viewport',
          iconAllowOverlap: true,
          iconOpacity: kMapDebug ? _offscreenOpacityExpression : null,
          // Under pitch, lower-on-screen (nearer) previews must paint over
          // farther ones; the default draw order ignores screen depth.
          symbolZOrder: 'viewport-y',
        ),
      );

      await c.addGeoJsonSource(kTextMarkerSource, empty);
      // Text-only clusters render as a native symbol rather than a composed
      // bitmap: iconImage and textField are both feature properties on this
      // one layer (loading vs. resolved swaps the frame and supplies the
      // body), matching kPreviewLayer's own iconAllowOverlap/rotation/pitch/
      // zOrder conventions. iconAnchor bottom matches kPreviewLayer too.
      // Every size, colour and offset here comes from kMarkerStyle, which the
      // frame images and the line breaking are built from as well — the text
      // must render at the size it was broken at, and the frame must be the
      // width the wrap was measured against.
      // iconColor is set because the frame is a plain SDF image (alpha-only,
      // no colour of its own) and SDF's own default tint is black, not the
      // white the frame is designed to read as.
      await c.addSymbolLayer(
        kTextMarkerSource,
        kTextMarkerLayer,
        SymbolLayerProperties(
          iconImage: [Expressions.get, 'iconImage'],
          iconSize: 1,
          iconAnchor: 'bottom',
          // Screen-space, matching kPreviewLayer — and applied to the text as
          // well, so the body rides with the frame it sits in rather than
          // staying behind at the ground point.
          iconTranslate: [0, -kMarkerStyle.cardFloatPx],
          iconTranslateAnchor: 'viewport',
          textTranslate: [0, -kMarkerStyle.cardFloatPx],
          textTranslateAnchor: 'viewport',
          iconColor: markerColorHex(kMarkerStyle.frameColor),
          iconRotationAlignment: 'viewport',
          iconPitchAlignment: 'viewport',
          iconAllowOverlap: true,
          textField: [Expressions.get, 'text'],
          textSize: kMarkerStyle.textFontSizePx,
          textColor: markerColorHex(kMarkerStyle.textColor),
          textMaxWidth: kMarkerStyle.textMaxWidthEms,
          textLineHeight: kMarkerStyle.textLineHeightMultiple,
          textAnchor: 'left',
          textJustify: 'left',
          textOffset: [
            kMarkerStyle.textOffsetEms.dx,
            kMarkerStyle.textOffsetEms.dy,
          ],
          textRotationAlignment: 'viewport',
          textPitchAlignment: 'viewport',
          textAllowOverlap: true,
          iconOpacity: kMapDebug ? _offscreenOpacityExpression : null,
          textOpacity: kMapDebug ? _offscreenOpacityExpression : null,
          symbolZOrder: 'viewport-y',
        ),
      );

      await c.addGeoJsonSource(kPinRadiusSource, empty);
      await c.addCircleLayer(
        kPinRadiusSource,
        kPinRadiusLayer,
        CircleLayerProperties(
          circleRadius: pinRadiusExpression(),
          circleColor: markerColorHex(kMapLayerStyle.pinRadiusColor),
          circleOpacity: kMapLayerStyle.pinRadiusFillOpacity,
          circleStrokeWidth: kMapLayerStyle.pinRadiusStrokeWidthPx,
          circleStrokeColor: markerColorHex(kMapLayerStyle.pinRadiusColor),
          circleStrokeOpacity: kMapLayerStyle.pinRadiusStrokeOpacity,
        ),
        enableInteraction: false,
      );

      await c.addGeoJsonSource(kPinSource, empty);
      await c.addCircleLayer(
        kPinSource,
        kPinLayer,
        CircleLayerProperties(
          circleRadius: kMapLayerStyle.pinDotRadiusPx,
          circleColor: markerColorHex(kMapLayerStyle.pinColor),
        ),
        enableInteraction: false,
      );

      // Debug capture. Added last but anchored below the ghost stratum, so
      // it sits over the basemap and the patina without covering any cluster
      // layer, and a throw here cannot take an earlier layer's add with it.
      if (kMapDebug) {
        await c.addGeoJsonSource(kCaptureQuadSource, empty);
        await c.addFillLayer(
          kCaptureQuadSource,
          kCaptureQuadLayer,
          FillLayerProperties(
            fillColor: markerColorHex(kCaptureQuadColor),
            fillOpacity: kCaptureQuadFillOpacity,
          ),
          belowLayerId: kGhostClusterHullLayer,
          enableInteraction: false,
        );
        await c.addLineLayer(
          kCaptureQuadSource,
          kCaptureQuadOutlineLayer,
          LineLayerProperties(
            lineColor: markerColorHex(kCaptureQuadColor),
            lineWidth: kCaptureQuadOutlineWidthPx,
          ),
          belowLayerId: kGhostClusterHullLayer,
          enableInteraction: false,
        );

        // Bands sit above every cluster layer but below the connector and
        // card layers, so a band reads against the markers standing on it
        // rather than over them.
        await c.addGeoJsonSource(kViewQuadBandSource, empty);
        await c.addFillLayer(
          kViewQuadBandSource,
          kViewQuadBandLayer,
          FillLayerProperties(
            fillColor: [Expressions.get, 'bandColor'],
            fillOpacity: kViewQuadBandOpacity,
          ),
          belowLayerId: kConnectorLayer,
          enableInteraction: false,
        );

        // No belowLayerId: the probe answers a paint-order question, so it
        // has to sit on top of everything, not slot into the stack it's
        // testing.
        for (final image in await composeOrderProbeImages()) {
          await c.addImage(image.name, image.bytes, false);
        }
        await c.addGeoJsonSource(kOrderProbeSource, empty);
        await c.addSymbolLayer(
          kOrderProbeSource,
          kOrderProbeLayer,
          SymbolLayerProperties(
            iconImage: [Expressions.get, 'iconImage'],
            iconSize: 1,
            iconAnchor: 'bottom',
            iconRotationAlignment: 'viewport',
            iconPitchAlignment: 'viewport',
            iconAllowOverlap: true,
            symbolZOrder: 'viewport-y',
          ),
          enableInteraction: false,
        );
      }

      // Style load awaits real image composition before reaching here, so
      // the screen can be gone by now — and the binding reads providers off
      // a container that would already be disposed.
      if (!mounted) return;
      await _patinaVectorBinding?.onStyleLoaded(c);

      if (mounted) {
        setState(() => _styleLoaded = true);
        final scene = ref.read(mapSceneProvider);
        _renderer?.apply(scene);
        // A style reload re-adds every layer visible, so a toggle held across
        // one would silently come back on.
        if (kMapDebug && _markersHidden) unawaited(_applyMarkerVisibility());
        // A style reload wipes kOrderProbeSource along with every other
        // custom source, so a probe held active across one goes blank
        // without this.
        if (kMapDebug && _orderProbeActive && _orderProbeCollection != null) {
          unawaited(
            c.setGeoJsonSource(kOrderProbeSource, _orderProbeCollection!),
          );
        }
        // Covers the ordering the previewSelectionProvider listener (in
        // build()) can't: a selection that resolved before style load
        // finished never fires a further change for that listener to catch,
        // so without this the first settle would have no lines until some
        // later selection change or camera nudge.
        if (!_firstConnectorsPublished &&
            _connectorsSettled &&
            ref.read(previewSelectionProvider).selected.isNotEmpty) {
          _tryPublishConnectors();
        }
        // Centre on the user if location arrived before the style finished loading.
        if (!_hasCentredOnUser) {
          final pos = ref.read(locationProvider).value;
          if (pos != null) {
            _hasCentredOnUser = true;
            _controller?.animateCamera(
              CameraUpdate.newLatLngZoom(
                LatLng(pos.latitude, pos.longitude),
                14,
              ),
            );
          }
        }
      }
    } catch (e, st) {
      debugPrint('[STYLE] ERROR: $e\n$st');
    }
  }

  // ── Camera ─────────────────────────────────────────────────────────────────

  /// Evaluates a camera pose against [clusterBinProvider]. Called from both
  /// [_onCameraMove], so a bin crossing swaps the display mid-gesture, and
  /// [_onCameraIdle] to confirm the settle, keeping every parameter besides
  /// zoom/latDeg in one place. The notifier's hysteresis decides whether a
  /// boundary is actually crossed, so a per-frame call doesn't thrash.
  ///
  /// viewportRatio stays 1.0 until a compact/drill-in view feeds a smaller
  /// window.
  void _evaluateClusterBin({required double zoom, required double latDeg}) {
    ref
        .read(clusterBinProvider.notifier)
        .update(
          effectiveDistanceMetres(
            zoom: zoom,
            latDeg: latDeg,
            viewportRatio: 1.0,
          ),
        );
  }

  /// Counts of the two camera callbacks, so a run shows whether a settle is one
  /// idle or a stream of them, and whether moves are interleaved with it.
  int _idleCount = 0;
  int _moveCount = 0;

  /// Reports a camera hold's start into the latch of concurrently active
  /// holds. The first hold hides the connectors immediately: each tick's
  /// moveCamera write fires its own native idle, which would otherwise
  /// republish mid-gesture hundreds of times over one hold.
  void _onCameraHoldBegin() {
    _activeCameraHolds++;
    if (_activeCameraHolds == 1) _hideConnectors();
  }

  /// Reports a camera hold's end into the latch. The last hold retries the
  /// connector publish unconditionally — the sequencer's content guard makes
  /// a no-op retry free, so a selection change mid-hold needs no separate
  /// handling; release rebuilds from whatever is current.
  void _onCameraHoldEnd() {
    _activeCameraHolds--;
    if (_activeCameraHolds == 0) _tryPublishConnectors();
  }

  /// Shows or hides the whole marker stack (see [_markersHidden]).
  ///
  /// Uses the plugin's own `setLayerVisibility` rather than a
  /// `setLayerProperties` write carrying `visibility`: the latter sends
  /// `toJson(skipNulls: false)`, so every property not restated in the call
  /// is written as null and reset to its spec default — `iconImage` and
  /// `iconAllowOverlap` among them. The dedicated call is its own channel
  /// method and touches nothing else.
  Future<void> _applyMarkerVisibility() async {
    final c = _controller;
    if (c == null || !_styleLoaded) return;
    for (final layer in _kMarkerLayers) {
      await c.setLayerVisibility(layer, !_markersHidden);
    }
  }

  Future<void> _toggleMarkers() async {
    setState(() => _markersHidden = !_markersHidden);
    await _applyMarkerVisibility();
  }

  /// Writes the view quad's band slices, or clears them when they're toggled
  /// off or no settle has produced a quad yet. Toggling swaps the source
  /// rather than the layer's `visibility`, since `setLayerProperties` nulls
  /// every property it isn't given and would take the fill colour with it.
  Future<void> _writeViewQuadBands() async {
    final c = _controller;
    if (c == null || !_styleLoaded) return;
    final pairs = ref.read(viewQuadProvider);
    await c.setGeoJsonSource(
      kViewQuadBandSource,
      _bandsShown && pairs != null
          ? featureCollection(
              viewQuadBandFeatures(
                quadFromCornerPairs(pairs),
                bands: kViewQuadBandCount,
                nearColor: kMapLayerStyle.clusterHullRingInnerColor,
                farColor: kMapLayerStyle.clusterHullRingOuterColor,
              ),
            )
          : emptyFc(),
    );
  }

  Future<void> _toggleViewQuadBands() async {
    setState(() => _bandsShown = !_bandsShown);
    await _writeViewQuadBands();
  }

  /// Freezes or releases the debug capture (see [_captureFrozen]), drawing
  /// the settle's view quad on the ground while frozen.
  ///
  /// Releasing re-applies the live scene by hand: the renderer diffs against
  /// what it last wrote, which is the frozen state, so without this the map
  /// would keep the captured markers until some later scene change.
  Future<void> _toggleCapture() async {
    final frozen = !_captureFrozen;
    setState(() => _captureFrozen = frozen);
    final c = _controller;
    if (c == null || !_styleLoaded) return;

    final pairs = ref.read(viewQuadProvider);
    await c.setGeoJsonSource(
      kCaptureQuadSource,
      frozen && pairs != null
          ? featureCollection([viewQuadFeature(quadFromCornerPairs(pairs))])
          : emptyFc(),
    );
    if (!frozen && mounted) _renderer?.apply(ref.read(mapSceneProvider));
  }

  /// Starts or stops the symbol-order probe (see [_orderProbeActive]).
  ///
  /// The grid is generated once at toggle-on time, not per republish — the
  /// republish's whole point is testing whether the *same* feature
  /// collection keeps its tie-break on a rewrite, so regenerating it each
  /// timer tick would test nothing.
  Future<void> _toggleOrderProbe() async {
    final active = !_orderProbeActive;
    setState(() => _orderProbeActive = active);
    final c = _controller;
    if (c == null || !_styleLoaded) return;

    _orderProbeTimer?.cancel();
    if (!active) {
      _orderProbeCollection = null;
      await c.setGeoJsonSource(kOrderProbeSource, emptyFc());
      return;
    }

    final target = c.cameraPosition?.target;
    if (target == null) return;
    final collection = featureCollection(
      orderProbeFeatures(
        centerLat: target.latitude,
        centerLng: target.longitude,
      ),
    );
    _orderProbeCollection = collection;
    await c.setGeoJsonSource(kOrderProbeSource, collection);
    _orderProbeTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      final collection = _orderProbeCollection;
      if (collection != null) c.setGeoJsonSource(kOrderProbeSource, collection);
    });
  }

  Future<void> _onCameraIdle() async {
    if (_controller == null || !_styleLoaded) return;
    if (_logConnectorProjectionDrift) {
      debugPrint('connector-callback idle #${++_idleCount} move=$_moveCount');
    }
    settleProfiler.beginSettle();
    _cameraSettled = true;
    final pos = _controller!.cameraPosition;
    final viewportSize = MediaQuery.of(context).size;
    if (pos != null && _connectorsSettled) {
      _firstConnectorsPublished = true;
      _publishConnectors(pos, viewportSize);
    }

    final zoom = pos?.zoom ?? kInitialZoom;
    final latDeg = pos?.target.latitude ?? kClusterBinReferenceLatDeg;
    _pitchNotifier.value = pos?.tilt ?? 0.0;
    _bearingNotifier.value = pos?.bearing ?? 0.0;
    _distNotifier.value = cameraDistanceMetres(
      zoom: zoom,
      latDeg: latDeg,
      viewportHeightPx: viewportSize.height,
    );
    _evaluateClusterBin(zoom: zoom, latDeg: latDeg);
    // Resumes the ladder drain the gesture paused (see
    // ClustersNotifier.markCameraBusy).
    ref.read(clustersProvider.notifier).markCameraIdle();

    final region = await _controller!.getVisibleRegion();
    if (!mounted) return;

    // Forwarded even while the overlay is disabled — the provider only
    // remembers the settle then, so enabling composes without a fresh one.
    if (pos != null) {
      final devicePixelRatio = MediaQuery.of(context).devicePixelRatio;
      final pairs = await _patinaVectorBinding!.capturePatinaCornerPairs(
        _controller!,
        region,
        viewportSize,
        devicePixelRatio,
      );
      if (!mounted) return;
      ref.read(viewQuadProvider.notifier).update(pairs);
      // Bands follow the quad, so they hold still under a capture freeze for
      // the same reason the frozen quad outline does.
      if (kMapDebug && _bandsShown && !_captureFrozen) {
        await _writeViewQuadBands();
        if (!mounted) return;
      }
      final fix = ref.read(locationProvider).value;
      // Bands anchor to the user's location; until a real fix arrives they
      // anchor to the camera target instead, so acquisition can still
      // start around wherever the camera is looking.
      final userLocation = fix != null
          ? (lat: fix.latitude, lng: fix.longitude)
          : (lat: pos.target.latitude, lng: pos.target.longitude);
      ref
          .read(patinaVectorOverlayProvider.notifier)
          .onCameraIdle(
            pos,
            pairs,
            userLocation: userLocation,
            devicePixelRatio: devicePixelRatio,
          );
    }

    final bounds = (
      minLat: region.southwest.latitude,
      maxLat: region.northeast.latitude,
      minLng: region.southwest.longitude,
      maxLng: region.northeast.longitude,
    );
    _lastRealRegion = bounds;
    _zoomAtFetch = zoom;
    final padded = padBounds(bounds, kCullPadFraction);
    _lastWrittenPad = padded;
    ref.read(cameraStrictViewportProvider.notifier).update(bounds);
    ref.read(cameraViewportProvider.notifier).update(padded);
  }

  /// Fires on every frame of a camera gesture, pushed from native with no
  /// await. Records a sample and, only when the approximated live view is
  /// about to outrun the last-written pad, triggers a re-cull that leads the
  /// pad ahead of travel. The hot path otherwise never round-trips to the
  /// platform.
  void _onCameraMove(CameraPosition position) {
    if (_controller == null || !_styleLoaded) return;
    _moveCount++;
    _cameraSettled = false;
    _hideConnectors();
    // The compass needle and pitch glyph are always on screen, so they track
    // live mid-gesture rather than waiting for camera idle — including during
    // a hold-drag's own moveCamera writes, which fire this callback.
    _bearingNotifier.value = position.bearing;
    _pitchNotifier.value = position.tilt;
    // Pauses the ladder drain for the gesture's duration (see
    // ClustersNotifier.markCameraBusy). Above the early returns below, so a
    // crossing swaps the display even before the first _onCameraIdle.
    ref.read(clustersProvider.notifier).markCameraBusy();
    _evaluateClusterBin(zoom: position.zoom, latDeg: position.target.latitude);

    final lastRegion = _lastRealRegion;
    if (lastRegion == null) return; // nothing to approximate from yet

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _cameraSamples.add((
      lat: position.target.latitude,
      lng: position.target.longitude,
      zoom: position.zoom,
      timestampMs: nowMs,
    ));
    _pruneCameraSamples(nowMs);

    final rawMotion = cameraVelocity(_cameraSamples);
    final panSpeedMetresPerSec = distanceMetres(
      position.target.latitude,
      position.target.longitude,
      position.target.latitude + rawMotion.panLatPerSec,
      position.target.longitude + rawMotion.panLngPerSec,
    );
    // A stopped finger still reports sub-pixel pan noise, discarded below the
    // floor rather than leading the pad in a spurious direction. Zoom rate is
    // never floored.
    final motion = panSpeedMetresPerSec < kMinPanSpeedMetresPerSec
        ? (
            panLatPerSec: 0.0,
            panLngPerSec: 0.0,
            zoomPerSec: rawMotion.zoomPerSec,
          )
        : rawMotion;

    final live = approximateLiveBounds(lastRegion, _zoomAtFetch, (
      lat: position.target.latitude,
      lng: position.target.longitude,
    ), position.zoom);

    final lastPad = _lastWrittenPad;
    if (lastPad != null) {
      final safeInner = padBounds(lastPad, -kCullTriggerMarginFraction);
      if (boundsContains(safeInner, live)) return; // still safely covered
    }

    _recullForMotion(motion);
  }

  /// Trims samples older than [kVelocityWindowMs] from the front of the ring
  /// buffer, always leaving at least two so cameraVelocity has an oldest and
  /// a newest to difference.
  void _pruneCameraSamples(int nowMs) {
    final cutoffMs = nowMs - kVelocityWindowMs;
    while (_cameraSamples.length > 2 &&
        _cameraSamples.first.timestampMs < cutoffMs) {
      _cameraSamples.removeAt(0);
    }
  }

  /// Fetches the accurate box, then writes a pad unioning it with where
  /// [motion] says the camera is heading. The one platform round trip the
  /// demand-driven gate exists to keep infrequent.
  Future<void> _recullForMotion(CameraMotion motion) async {
    if (_recullInFlight || _controller == null) return;
    _recullInFlight = true;
    try {
      final region = await _controller!.getVisibleRegion();
      if (!mounted) return;
      final bounds = (
        minLat: region.southwest.latitude,
        maxLat: region.northeast.latitude,
        minLng: region.southwest.longitude,
        maxLng: region.northeast.longitude,
      );
      _lastRealRegion = bounds;
      _zoomAtFetch = _controller!.cameraPosition?.zoom ?? _zoomAtFetch;

      final extrapolated = extrapolateBounds(
        bounds,
        motion,
        kLookaheadSeconds,
        kMaxLeadAreaFactor,
      );
      final motionPad = padBounds(
        unionBounds(bounds, extrapolated),
        kCullPadFraction,
      );
      _lastWrittenPad = motionPad;
      ref.read(cameraStrictViewportProvider.notifier).update(bounds);
      ref.read(cameraViewportProvider.notifier).update(motionPad);
    } finally {
      _recullInFlight = false;
    }
  }

  void _recentre() {
    final position = ref.read(locationProvider).value;
    if (position == null) return;
    _controller?.animateCamera(
      CameraUpdate.newLatLng(LatLng(position.latitude, position.longitude)),
    );
  }

  /// Tap-reset for the pitch control — tilt only, bearing untouched.
  void _resetPitch() {
    final camera = _controller?.cameraPosition;
    if (camera == null) return;
    final newCameraPosition = CameraPosition(
      bearing: camera.bearing,
      target: camera.target,
      tilt: 0.0,
      zoom: camera.zoom,
    );
    _controller?.animateCamera(
      CameraUpdate.newCameraPosition(newCameraPosition),
    );
  }

  /// Tap-reset for the compass control — bearing only, tilt untouched.
  void _resetCompass() => _controller?.animateCamera(CameraUpdate.bearingTo(0));

  // Target and zoom captured when a pitch hold engages, re-asserted on every
  // drag tick — see _onPitchDrag.
  LatLng? _pitchHoldTarget;
  double? _pitchHoldZoom;

  /// Start value for the pitch hold; also anchors the camera's target and
  /// zoom for the duration of the hold (the control calls this exactly once,
  /// when the hold engages).
  double _pitchHoldStart() {
    final camera = _controller?.cameraPosition;
    _pitchHoldTarget = camera?.target;
    _pitchHoldZoom = camera?.zoom;
    return camera?.tilt ?? 0.0;
  }

  /// Live camera write during a pitch hold-drag — `moveCamera` for 1:1 feel.
  /// Sends the full camera position with target and zoom pinned to the
  /// hold's anchors: iOS's altitude-based camera re-derives its viewing
  /// distance when a write leaves them unspecified.
  void _onPitchDrag(double tilt) {
    final camera = _controller?.cameraPosition;
    if (camera == null) return;
    _controller?.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: _pitchHoldTarget ?? camera.target,
          zoom: _pitchHoldZoom ?? camera.zoom,
          bearing: camera.bearing,
          tilt: tilt,
        ),
      ),
    );
  }

  /// Live camera write during a compass hold-drag. [bearing] is the engine's
  /// unbounded accumulated value (can exceed 0-360 in either direction);
  /// normalised before it reaches the native camera.
  void _onCompassDrag(double bearing) =>
      _controller?.moveCamera(CameraUpdate.bearingTo(wrapDegrees(bearing)));

  // ── Connectors ─────────────────────────────────────────────────────────────

  /// The sequencer's injected write — a no-op once the controller is gone
  /// (disposal, or a pending write landing after it), so a coalesced write
  /// dispatched post-teardown can't reach a dead controller.
  Future<void> _writeConnectorSource(Map<String, dynamic> source) {
    final c = _controller;
    if (c == null) return Future.value();
    _connectorTimer?.cancel();
    _setConnectorDisplay(0.0, "none");
    return c.setGeoJsonSource(kConnectorSource, source);
  }

  /// Delays the reveal until the renderer has finished placing the last write.
  Timer? _connectorTimer;

  /// Schedules the reveal for a landed publish; a landed hide only stops one.
  void _onLanded(bool shown) {
    if (shown) {
      _setConnectorDisplay(0.0, "visible");
      _connectorTimer?.cancel();
      // Maplibre was causing connectors to flicker in and out before fading in.
      // Wait out this flickering period before fading in connectors.
      _connectorTimer = Timer(
        const Duration(milliseconds: 800),
        () => _setConnectorDisplay(1.0, 'visible'),
      );
    } else {
      _connectorTimer?.cancel();
    }
  }

  Future<void> _setConnectorDisplay(double opacity, String? visibility) async {
    final c = _controller;
    if (c == null) return;
    await Future.wait([
      c.setLayerProperties(
        kConnectorLayer,
        _connectorLayerProperties(opacity: opacity, visibility: visibility),
      ),
      c.setLayerProperties(
        kConnectorPointerLayer,
        _connectorPointerLayerProperties(
          opacity: opacity,
          visibility: visibility,
        ),
      ),
    ]);
  }

  SymbolLayerProperties _connectorLayerProperties({
    double opacity = 0,
    dynamic visibility = "none",
  }) {
    return SymbolLayerProperties(
      iconImage: [Expressions.get, 'iconImage'],
      // Per feature, cancelling the renderer's perspective scaling of point
      // symbols; a connector piece's drawn size is its geometry, so being
      // scaled by its own depth breaks the joins between pieces.
      iconSize: [Expressions.get, 'iconScale'],
      iconAnchor: 'center',
      iconRotate: [Expressions.get, 'iconRotate'],
      iconRotationAlignment: 'viewport',
      iconPitchAlignment: 'viewport',
      iconAllowOverlap: true,
      iconIgnorePlacement: true,
      symbolSortKey: [Expressions.get, 'sortKey'],
      iconOpacity: opacity,
      visibility: visibility,
    );
  }

  SymbolLayerProperties _connectorPointerLayerProperties({
    double opacity = 0,
    dynamic visibility = "none",
  }) {
    return SymbolLayerProperties(
      iconImage: [Expressions.get, 'iconImage'],
      iconSize: [Expressions.get, 'iconScale'],
      iconAnchor: 'center',
      // In the card's composed pixels, so the renderer's depth scaling
      // carries the pointer with the card's edge rather than away from it.
      iconOffset: [Expressions.get, 'iconOffset'],
      iconTranslate: [0, -kMarkerStyle.cardFloatPx],
      iconTranslateAnchor: 'viewport',
      iconRotate: [Expressions.get, 'iconRotate'],
      iconRotationAlignment: 'viewport',
      iconPitchAlignment: 'viewport',
      iconAllowOverlap: true,
      iconIgnorePlacement: true,
      symbolSortKey: [Expressions.get, 'sortKey'],
      iconOpacity: opacity,
      visibility: visibility,
    );
  }

  /// Rebuilds the connector pieces for every selected marker from the
  /// settled pose and hands the result to [_connectorSequencer].
  ///
  /// Positions come from projecting each marker's seed and its centroid, so
  /// they are only valid for the pose that produced them — which is why
  /// [_hideConnectors] clears the source the moment the camera moves rather
  /// than letting stale pieces drift.
  void _publishConnectors(CameraPosition pos, Size viewportSize) {
    final projection = CameraProjection(
      targetLat: pos.target.latitude,
      targetLng: pos.target.longitude,
      zoom: pos.zoom,
      bearingDegrees: pos.bearing,
      tiltDegrees: pos.tilt,
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      insetTop: _appliedContentInsets.top,
      insetBottom: _appliedContentInsets.bottom,
      insetLeft: _appliedContentInsets.left,
      insetRight: _appliedContentInsets.right,
    );

    if (_logConnectorProjectionDrift) {
      unawaited(_logProjectionDrift(projection));
    }

    final features = <Map<String, dynamic>>[];
    for (final cluster in ref.read(previewSelectionProvider).selected) {
      final ground = projection.project(cluster.seed.lat, cluster.seed.lng);
      final centroid = projection.project(
        cluster.centroid.lat,
        cluster.centroid.lng,
      );
      // The card's float is a ground-applied translate (measured, connector
      // probes), so its drawn foot is not simply cardFloatPx above the
      // projected centroid — it foreshortens under tilt exactly as the
      // renderer's own translated matrix does.
      final cardScreen = projection.groundTranslatedProject(
        cluster.centroid.lat,
        cluster.centroid.lng,
        dxViewportPx: 0,
        dyViewportPx: -kMarkerStyle.cardFloatPx,
      );
      if (ground == null || centroid == null || cardScreen == null) continue;
      final cardScale = projection.symbolPerspectiveScale(cardScreen.sy);
      features.addAll(
        connectorFeatures(
          seedId: cluster.seed.id,
          groundScreen: ground,
          // Each piece is emitted at the ground coordinate under its own screen
          // position, so none of them needs an icon-offset for the perspective
          // to distort.
          // The pointer is emitted at this coordinate rather than at its own,
          // so its offset is scaled by whatever the card's is.
          cardAnchorLat: cluster.centroid.lat,
          cardAnchorLng: cluster.centroid.lng,
          unproject: projection.unproject,
          symbolPerspectiveScale: projection.symbolPerspectiveScale,
          cardScreen: cardScreen,
          emissionDivisor: _connectorEmissionDivisor(cardScale),
          // Screen depth, shared by every piece so one connector sorts as a
          // unit against other markers.
          sortKey: centroid.sy,
          frameSize: cluster.seed.postType != PostType.textOnly
              ? kMarkerStyle.photoSize
              : kMarkerStyle.textSize,
        ),
      );
    }

    _connectorSequencer.publish({
      'type': 'FeatureCollection',
      'features': _publishConnectorCalibration
          ? _calibrationFeatures(projection, features)
          : features,
    }, shown: features.isNotEmpty);
  }

  /// Divisor the emitted pointer offset is divided by, so the renderer's own
  /// re-scaling of a symbol's offset lands it back at the screen-pixel vector
  /// the geometry solved for. iOS scales a symbol's stored offset by the same
  /// ratio it scales its image ([cardScale], cancelling exactly); Android
  /// draws the offset 1:1 at every depth regardless (measured, connector
  /// probes — `marker-native-layers-handoff.md`, "Renderer behaviour").
  double _connectorEmissionDivisor(double cardScale) =>
      Platform.isIOS ? cardScale : 1.0;

  /// Pixel scale the connector's strip and corner images compose at.
  ///
  /// The device ratio on both platforms. The two plugins take different routes
  /// to it — iOS tags the bitmap with the screen scale (`UIImage(data:scale:)`)
  /// and Android strips density outright (`inScaled = false`, `inDensity = 0`)
  /// — but both land on the composed logical size, so neither needs a special
  /// case. Composing at 1 renders a screen-scale too small on iOS.
  double get _connectorImageScale =>
      ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1.0;

  /// Whether to publish a calibration line instead of the real connectors.
  ///
  /// Ten 40px strips laid end to end down the middle of the screen, each at the
  /// ground coordinate under its own centre — the same placement path a real
  /// connector uses. They should render as one unbroken 400px line from y=200 to
  /// y=600. Any gap is the amount a strip falls short of its own nominal length,
  /// and since every segment is the same length every gap is the same size, so
  /// `gap / 40` is the scale error as a fraction. Isolated from map content so it
  /// can be measured off a screenshot rather than guessed at.
  static const bool _publishConnectorCalibration = false;

  /// Whether to measure [CameraProjection] against the renderer's own
  /// projection at each settle. Costs a channel round trip per settle, so it
  /// stays off outside of diagnosing connector placement.
  static const bool _logConnectorProjectionDrift = false;

  /// The real connectors, plus a short tick placed at the exact coordinate each
  /// pointer is placed at.
  ///
  /// The tick and the pointer go through one placement path and differ only in
  /// which image they name, so comparing them separates the two things that look
  /// identical on screen:
  ///
  /// - **Tick and arrow coincide, both sitting off the card's edge** — placement
  ///   is right and the card is not drawn where the geometry believes it is, so
  ///   the fault is in the card's own size or position.
  /// - **Tick and arrow diverge** — placement is right and the arrow's own image
  ///   is at fault: its canvas, its centring, or how `icon-size` scales it.
  ///
  /// Either way the answer is read off a screenshot rather than inferred.
  List<Map<String, dynamic>> _calibrationFeatures(
    CameraProjection projection,
    List<Map<String, dynamic>> connectors,
  ) {
    final ticks = <Map<String, dynamic>>[];

    void tick(double sx, double sy) {
      final at = projection.unproject(sx, sy);
      if (at == null) return;
      ticks.add({
        'type': 'Feature',
        'id': 'tick-${ticks.length}',
        'geometry': {
          'type': 'Point',
          'coordinates': [at.lng, at.lat],
        },
        'properties': {
          'seedId': 'calibration',
          'iconImage': connectorRunImageName(
            kMarkerStyle.connectorRunBucketsPx.first,
          ),
          'iconScale': 1.0 / projection.symbolPerspectiveScale(sy),
          'iconRotate': 0,
          'sortKey': 1e9,
        },
      });
    }

    for (final cluster in ref.read(previewSelectionProvider).selected) {
      final centroid = projection.project(
        cluster.centroid.lat,
        cluster.centroid.lng,
      );
      if (centroid == null) continue;

      final frame = cluster.seed.postType != PostType.textOnly
          ? kMarkerStyle.photoSize
          : kMarkerStyle.textSize;
      final scale = projection.symbolPerspectiveScale(centroid.sy);
      final bottom = centroid.sy - kMarkerStyle.cardFloatPx;
      final halfWidth = frame.width * scale / 2;
      final top = bottom - frame.height * scale;

      // The four corners of the rectangle the geometry believes the frame
      // occupies. They should land exactly on the frame's visible corners; any
      // daylight between them is the frame being a different size than assumed,
      // which is what would put the arrow off its edge.
      for (final x in [centroid.sx - halfWidth, centroid.sx + halfWidth]) {
        for (final y in [top, bottom]) {
          tick(x, y);
        }
      }
    }
    return [...connectors, ...ticks];
  }

  /// Logs how far [CameraProjection] disagrees with the renderer's own
  /// projection, per selected marker, for the seed and the centroid separately.
  ///
  /// The connector's card end is positioned from the projected centroid and its
  /// ground end from the projected seed, so a disagreement that differs between
  /// those two points pulls the line away from the card it is meant to meet.
  /// Screen position scales with zoom, so a relative error stays invisible when
  /// zoomed out and becomes pixels when zoomed in.
  Future<void> _logProjectionDrift(CameraProjection projection) async {
    final c = _controller;
    if (c == null) return;
    final clusters = ref.read(previewSelectionProvider).selected;
    if (clusters.isEmpty) return;

    final coords = <LatLng>[];
    for (final cluster in clusters) {
      coords
        ..add(LatLng(cluster.seed.lat, cluster.seed.lng))
        ..add(LatLng(cluster.centroid.lat, cluster.centroid.lng));
    }
    final native = await c.toScreenLocationBatch(coords);
    if (!mounted) return;

    // seam: the Android plugin answers in device pixels where iOS answers in
    // logical ones, so only one platform needs the ratio divided back out.
    final ratio = MediaQuery.of(context).devicePixelRatio;
    final divisor = Platform.isAndroid ? ratio : 1.0;

    for (var i = 0; i < clusters.length; i++) {
      final cluster = clusters[i];
      final mine = [
        projection.project(cluster.seed.lat, cluster.seed.lng),
        projection.project(cluster.centroid.lat, cluster.centroid.lng),
      ];
      for (var end = 0; end < 2; end++) {
        final ours = mine[end];
        if (ours == null) continue;
        final theirs = native[i * 2 + end];
        final dx = ours.sx - theirs.x / divisor;
        final dy = ours.sy - theirs.y / divisor;
        debugPrint(
          'connector-drift zoom=${projection.zoom.toStringAsFixed(2)} '
          'tilt=${projection.tiltDegrees.toStringAsFixed(1)} '
          '${end == 0 ? 'seed    ' : 'centroid'} '
          'mine=(${ours.sx.toStringAsFixed(1)},${ours.sy.toStringAsFixed(1)}) '
          'native=(${(theirs.x / divisor).toStringAsFixed(1)},'
          '${(theirs.y / divisor).toStringAsFixed(1)}) '
          'delta=(${dx.toStringAsFixed(2)},${dy.toStringAsFixed(2)})',
        );
      }
    }
  }

  /// Empties the connector source. Pieces are placed for one pose; carrying
  /// them through a gesture would slide them off both ends.
  void _hideConnectors() => _connectorSequencer.hide();

  /// Republishes against the controller's current pose — the trigger both
  /// [_onStyleLoaded] and the [previewSelectionProvider] listener share. A
  /// no-op before the controller has ever reported one (nothing to project
  /// against yet); marks the first-publish gate satisfied either way so
  /// [_onStyleLoaded]'s own check never fires the special case twice.
  void _tryPublishConnectors() {
    final pos = _controller?.cameraPosition;
    if (pos == null) return;
    _firstConnectorsPublished = true;
    _publishConnectors(pos, MediaQuery.of(context).size);
  }

  // ── Pin placement ────────────────────────────────────────────────────────────

  Offset get _screenCentre {
    final size = MediaQuery.of(context).size;
    return Offset(size.width / 2, size.height / 2);
  }

  void _beginPlacement(double lat, double lng) {
    final size = MediaQuery.of(context).size;
    _ringRadiusPx = min(size.width, size.height) / 2 - _pinRingMarginPx;
    _placementZoom = zoomForPixelRadius(
      kMaxPinDistanceMetres,
      _ringRadiusPx,
      lat,
    ).clamp(kMinZoom, kMaxZoom);
    _preCaptureCamera = _controller?.cameraPosition;
    _anchorLat = lat;
    _anchorLng = lng;
    _pinOffset.value = _screenCentre;
    _lastValidOffset = _screenCentre;
    // Zero content insets during placement so the camera centre equals the
    // geometric _screenCentre that the overlay and _pinLatLng() assume.
    _lastAppliedInsetBottom = 0;
    _appliedContentInsets = EdgeInsets.zero;
    _controller?.updateContentInsets(EdgeInsets.zero);
    ref.read(createPostProvider.notifier).beginCreate();
    // Flatten tilt so the ring stays a true radius — a pitched view foreshortens
    // ground distance, letting the pin land past the intended 50 m circle.
    _placementBearing = _controller?.cameraPosition?.bearing ?? 0.0;
    _controller?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: LatLng(lat, lng),
          zoom: _placementZoom,
          tilt: 0,
          bearing: _placementBearing,
        ),
      ),
    );
  }

  // FAB tap: fetch a fresh one-shot high-accuracy position, fall back to the
  // last stream value if the plugin call fails or times out.
  Future<void> _onPinFabTap() async {
    if (_fabLoading) return;
    setState(() => _fabLoading = true);
    try {
      Position? pos;
      try {
        final getFn = ref.read(getCurrentPositionProvider);
        pos = await getFn().timeout(const Duration(seconds: 5));
      } catch (_) {
        pos = ref.read(locationProvider).value;
      }
      if (pos == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Waiting for your location…')),
          );
        }
        return;
      }
      _beginPlacement(pos.latitude, pos.longitude);
      setState(() => _placed = true);
    } finally {
      if (mounted) setState(() => _fabLoading = false);
    }
  }

  void _onNudgeStart(DragStartDetails _) {
    if (!ref.read(createPostProvider).active) return;
    setState(() => _dragging = true);
  }

  void _onNudgeUpdate(DragUpdateDetails d) {
    if (!ref.read(createPostProvider).active) return;
    _pinOffset.value += d.delta;
  }

  void _onNudgeEnd(DragEndDetails _) {
    if (!ref.read(createPostProvider).active) return;
    setState(() => _dragging = false);
    final delta = _pinOffset.value - _screenCentre;
    final inRange = delta.distanceSquared <= _ringRadiusPx * _ringRadiusPx;
    if (inRange) {
      _lastValidOffset = _pinOffset.value;
      setState(() => _placed = true);
    } else {
      _flashInvalidDrop(_pinOffset.value);
      if (_placed) {
        _pinOffset.value = _lastValidOffset;
      } else {
        _cancelCreate();
      }
    }
  }

  void _flashInvalidDrop(Offset at) {
    _invalidDrop.value = at;
    _invalidDropTimer?.cancel();
    _invalidDropTimer = Timer(_invalidDropFlash, () {
      if (mounted) _invalidDrop.value = null;
    });
  }

  /// The dropped coordinate, clamped to the 50 m radius in metres. Derived
  /// from the camera state placement itself set (anchor/zoom/bearing) rather
  /// than the plugin's screen→ground projection, whose pixel units differ
  /// between Android and iOS.
  ({double lat, double lng}) _pinLatLng() {
    final ground = latLngForScreenOffset(
      offset: _pinOffset.value,
      centre: _screenCentre,
      anchorLat: _anchorLat,
      anchorLng: _anchorLng,
      zoom: _placementZoom,
      bearingDeg: _placementBearing,
    );
    return clampLatLngToRadius(
      ground.lat,
      ground.lng,
      _anchorLat,
      _anchorLng,
      kMaxPinDistanceMetres,
    );
  }

  // ── Create-post actions ────────────────────────────────────────────────────

  // Options-bar Save-draft: location-only draft at the placed pin.
  Future<void> _onSaveDraftFromPin() async {
    if (!_placed) return;
    final ok = await requireAuth(ref, reason: 'save drafts');
    if (!ok) return;
    final ll = _pinLatLng();
    ref.read(createPostProvider.notifier).commitPin(ll.lat, ll.lng);
    try {
      await ref.read(createPostProvider.notifier).saveDraft();
      if (mounted) {
        setState(() {
          _placed = false;
          _dragging = false;
        });
        _invalidDrop.value = null;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Saved to drafts')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to save: $e')));
      }
    }
  }

  // Options-bar Create-post: commit the coordinate, open the compose panel.
  Future<void> _onOpenComposePanel() async {
    if (!_placed) return;
    final ll = _pinLatLng();
    ref.read(createPostProvider.notifier).commitPin(ll.lat, ll.lng);
    ref.read(panelStackProvider.notifier).push(const CreatePostEntry());
  }

  // Form's onSaveDraft callback — flushes body/vis then delegates to provider.
  Future<void> _onSaveDraftFromCompose(
    String body,
    Visibility visibility,
  ) async {
    final ok = await requireAuth(ref, reason: 'save drafts');
    if (!ok) return;
    final n = ref.read(createPostProvider.notifier);
    n.setBody(body);
    n.setVisibility(visibility);
    try {
      await n.saveDraft();
      ref.read(panelStackProvider.notifier).pop();
      setState(() {
        _placed = false;
        _dragging = false;
      });
      _invalidDrop.value = null;
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Saved to drafts')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to save: $e')));
      }
    }
  }

  // Form's onPublish callback.
  Future<void> _onPublishFromCompose(String body, Visibility visibility) async {
    final ok = await requireAuth(ref, reason: 'publish posts');
    if (!ok) return;
    final n = ref.read(createPostProvider.notifier);
    n.setBody(body);
    n.setVisibility(visibility);
    // Drop the camera snapshot before awaiting so the director doesn't restore
    // it on success — the user lands on the post location, not the browse camera.
    final cp = ref.read(createPostProvider);
    final isFreshCreate = cp.draftId == null;
    final lat = cp.lat;
    final lng = cp.lng;
    final snapshot = _preCaptureCamera;
    if (isFreshCreate) _preCaptureCamera = null;
    try {
      final id = await n.publish();
      ref.read(panelStackProvider.notifier).pop();
      setState(() {
        _placed = false;
        _dragging = false;
      });
      _invalidDrop.value = null;
      // Optimistically render the new post on the map (reconciled by the next
      // delta fetch), then open it — the same panel tapping its marker shows.
      if (id != null && lat != null && lng != null) {
        ref
            .read(mapDataProvider.notifier)
            .insertOptimistic(
              NearPoint(
                id: id,
                lat: lat,
                lng: lng,
                score: 0,
                publishedAt: DateTime.now().toUtc(),
                visibility: visibility,
                isFriend: false,
                isOwn: true,
                postType: PostType.textOnly,
              ),
            );
        final pos = ref.read(locationProvider).value;
        if (pos != null) {
          _pushDrillEntry(
            ClusterEntry(
              seedId: id,
              memberIds: [id],
              lat: pos.latitude,
              lng: pos.longitude,
              seedLat: lat,
              seedLng: lng,
            ),
          );
          // The publish landing is a lone post too — same detail-over-list
          // model as the feature-tap branch above. A fresh compose's photo is
          // on `cp.photo`; an edited draft's is on the original post (photos
          // can only be removed during edit, never swapped — see
          // CreatePostState.photoCleared).
          ref
              .read(panelStackProvider.notifier)
              .push(
                PostDetailEntry(
                  postId: id,
                  siblingIds: [id],
                  lat: lat,
                  lng: lng,
                  hasPhoto:
                      cp.photo != null ||
                      (cp.originalDraft?.image != null && !cp.photoCleared),
                ),
              );
        }
      }
    } catch (e) {
      // Restore snapshot so the user can retry and cancel restores the camera.
      if (isFreshCreate) _preCaptureCamera = snapshot;
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to publish: $e')));
      }
    }
  }

  // Adjust-pin affordance: pop the compose panel without canceling the surface.
  // Body/vis already flushed to the provider by the form's onDeactivate callback
  // (called from the button handler before this fires, then again from deactivate
  // when the panel actually pops — both are no-ops once the first flush runs).
  void _onAdjustPin() {
    ref.read(panelStackProvider.notifier).pop();
  }

  // Cancel / discard: clear provider state and close the whole surface. Used
  // both by the pre-compose cancel button (stack empty, a no-op collapse) and
  // by compose's discard (X always clears the whole stack, so an edit-draft
  // discard lands on browse, not back on Drafts).
  void _cancelCreate() {
    ref.read(createPostProvider.notifier).cancel();
    ref.read(panelStackProvider.notifier).collapse();
    setState(() {
      _placed = false;
      _dragging = false;
    });
    _invalidDrop.value = null;
  }

  Future<void> _openProfile() async {
    final ok = await requireAuth(ref, reason: 'view your profile');
    if (ok && mounted)
      ref.read(panelStackProvider.notifier).push(const ProfileEntry());
  }

  /// Sets the camera focal point for the entry revealed on top of the stack,
  /// shared by the panel-stack listener's push and pop branches so the mapping
  /// can't drift between them.
  ///
  /// [preservePrimaryId] carries the outgoing focus's primaryId into a
  /// revealed [ClusterEntry] instead of clearing it. Only pops set it, and it
  /// only preserves anything when a [PostDetailEntry] was popped, the sole
  /// setter of primaryId. It reads [mapFocusProvider] live rather than
  /// tracking a duplicate field, so a pop preserves whichever sibling paging
  /// last left on screen (see PostDetailPanel._onCardChanged).
  void _applyRevealedFocus(PanelEntry entry, {bool preservePrimaryId = false}) {
    switch (entry) {
      case ClusterEntry(
        :final seedLat,
        :final seedLng,
        :final centroidLat,
        :final centroidLng,
        :final extentMetres,
      ):
        final preservedId = preservePrimaryId
            ? ref.read(mapFocusProvider).primaryId
            : null;
        ref
            .read(mapFocusProvider.notifier)
            .centreOnPosition(
              centroidLat ?? seedLat,
              centroidLng ?? seedLng,
              extentMetres: extentMetres,
              postId: preservedId,
            );
      case PostDetailEntry(:final lat, :final lng, :final postId):
        ref
            .read(mapFocusProvider.notifier)
            .centreOnPosition(lat, lng, postId: postId);
      case ProfileEntry() || UserProfileEntry():
        final pos = ref.read(locationProvider).value;
        if (pos != null) {
          ref
              .read(mapFocusProvider.notifier)
              .centreOnPosition(pos.latitude, pos.longitude);
        }
      case AuthGateEntry() ||
          FriendsEntry() ||
          DraftsEntry() ||
          RecentlyDeletedEntry() ||
          EditProfileEntry() ||
          UserSearchEntry():
        ref.read(mapFocusProvider.notifier).clear();
      case CreatePostEntry():
        break; // director drives the pin/compose camera; no focal point here
    }
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final styleUrl = patinaStyleUrl(apiKey: apiKey);
    final panelStack = ref.watch(panelStackProvider);
    // Debug HUD readout — physical dist, cluster bin (the clustering key),
    // pitch, cluster count.
    final clusterBin = ref.watch(clusterBinProvider);
    final clusterCount = ref.watch(clustersProvider).length;
    final quadSplit = ref.watch(viewQuadSplitProvider);
    final createPost = ref.watch(createPostProvider);
    final active = createPost.active;
    final director = ref.watch(mapDirectorProvider);

    ref.listen(sessionExpiredProvider, (_, expired) {
      if (expired && mounted) {
        ref
            .read(panelStackProvider.notifier)
            .push(
              const AuthGateEntry(reason: 'continue', isSessionExpired: true),
            );
        Future.microtask(
          () => ref.read(sessionExpiredProvider.notifier).reset(),
        );
      }
    });

    ref.listen(locationProvider, (_, next) {
      next.whenData((pos) {
        if (!_hasCentredOnUser && _controller != null && _styleLoaded) {
          _hasCentredOnUser = true;
          _controller!.animateCamera(
            CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 14),
          );
        }
      });
    });

    ref.listen(mapSceneProvider, (_, scene) {
      if (!_styleLoaded || _captureFrozen) return;
      _renderer?.apply(scene);
    });

    // The connector is a function of pose and selection alike, but only
    // camera idle republished it — leaving stale lines once clusters
    // resolve mid-settle. Skipped while unsettled (camera moving or a
    // hold-adjust drag active): the settle republish is left idle/release-
    // driven, and _onCameraMove/_onCameraHoldBegin have already hidden the
    // source for the duration.
    ref.listen(previewSelectionProvider, (_, _) {
      if (!_styleLoaded || !_connectorsSettled) return;
      _tryPublishConnectors();
    });

    ref.listen(mapDirectorProvider, (prev, director) {
      // Transition: composing → placing (user tapped "Adjust pin"). Restore the
      // placement framing; the pixel overlay resumes on the preserved _pinOffset.
      final wasComposing =
          prev != null && !prev.contentVisible && prev.pinLat != null;
      final nowPlacing = !director.contentVisible && director.pinLat == null;
      if (wasComposing && nowPlacing) {
        // Zero insets before the isEmpty listener fires to avoid a redundant call.
        _lastAppliedInsetBottom = 0;
        _appliedContentInsets = EdgeInsets.zero;
        _controller?.updateContentInsets(EdgeInsets.zero);
        _controller?.animateCamera(
          CameraUpdate.newLatLngZoom(
            LatLng(_anchorLat, _anchorLng),
            _placementZoom,
          ),
        );
        return;
      }

      // Transition: active → inactive (cancel/save/publish). The provider cleared
      // state; the director flips returnOnClose false — animate the camera back.
      if ((prev?.returnOnClose ?? false) && !director.returnOnClose) {
        final cam = _preCaptureCamera;
        _preCaptureCamera = null;
        if (cam != null) {
          _controller?.animateCamera(
            CameraUpdate.newLatLngZoom(cam.target, cam.zoom),
          );
        }
      }

      if (director.focalLat != null &&
          director.focalLng != null &&
          (director.focalLat != prev?.focalLat ||
              director.focalLng != prev?.focalLng ||
              director.focalExtentMetres != prev?.focalExtentMetres)) {
        _reframeToFocal(_fractionForCurrentDetent());
      }
    });

    // Drill-in is unified onto shells as a top-down pose (see clustersProvider),
    // so the camera itself goes birdseye while a cluster panel is open — snapshot
    // pitch/bearing on open, restore on close. Position/zoom are left wherever
    // the panel leaves them (cluster panels "stay" on close); only the viewing
    // angle reverts. Self-contained to this panel type — doesn't reach into the
    // separate drill-stack rework.
    ref.listen(panelStackProvider.select((s) => s.isEmpty ? null : s.last), (
      prev,
      curr,
    ) {
      final wasCluster = prev is ClusterEntry;
      final isCluster = curr is ClusterEntry;
      if (!wasCluster && isCluster) {
        final cam = _controller?.cameraPosition;
        _preClusterCamera = cam;
        if (cam != null) {
          _controller?.animateCamera(
            CameraUpdate.newCameraPosition(
              CameraPosition(
                target: cam.target,
                zoom: cam.zoom,
                tilt: 0,
                bearing: 0,
              ),
            ),
          );
        }
      } else if (wasCluster && !isCluster) {
        final snap = _preClusterCamera;
        _preClusterCamera = null;
        final current = _controller?.cameraPosition;
        if (snap != null && current != null) {
          _controller?.animateCamera(
            CameraUpdate.newCameraPosition(
              CameraPosition(
                target: current.target,
                zoom: current.zoom,
                tilt: snap.tilt,
                bearing: snap.bearing,
              ),
            ),
          );
        }
      }
    });

    // Camera choreography: a push applies the new top's focal point; a pop
    // re-applies the *revealed* entry's focal point (drilling out must land
    // back where that level was looking) and popping to empty clears focus
    // entirely. Only push settles the sheet to the entry's own detent — a pop
    // reveals an entry that's already showing at whatever detent it was left
    // at.
    ref.listen(panelStackProvider.select((s) => s.length), (prev, curr) {
      final prevLength = prev ?? 0;
      if (curr == prevLength) return;
      final stack = ref.read(panelStackProvider);

      if (curr < prevLength) {
        if (stack.isEmpty) {
          ref.read(mapFocusProvider.notifier).clear();
        } else {
          _applyRevealedFocus(stack.last, preservePrimaryId: true);
        }
        return;
      }

      if (stack.isEmpty) return;
      final top = stack.last;
      if (top case CreatePostEntry(:final draft) when draft != null) {
        // Edit-draft: seed provider; director picks up focal from createPost coords.
        ref.read(createPostProvider.notifier).beginEdit(draft);
      }
      _applyRevealedFocus(top);

      final policy = ref.read(panelUxPolicyProvider);
      final remembered = ref.read(panelDetentProvider);
      final target = top.honoursRememberedDetent
          ? policy.clampDetent(remembered, top.supportedDetents)
          : top.initialDetent;
      _animateAndSettle(target, top);
    });

    // Paging within post detail (replaceTop) leaves stack length unchanged, so
    // the push-settle listener above never fires for it, yet a sibling can
    // need a different medium fraction. Deferred a frame because CardStack
    // keys PostCard by post id: paging mounts a fresh card and scrollable on
    // the next rebuild, and animating before that lands stalls the sheet's
    // ticker the same way [_animateAndSettle] guards against.
    ref.listen(panelStackProvider.select((s) => s.isEmpty ? null : s.last), (
      prev,
      curr,
    ) {
      if (prev is! PostDetailEntry || curr is! PostDetailEntry) return;
      if (prev.postId == curr.postId) return;
      if (ref.read(panelDetentProvider) != PanelDetent.medium) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_sheetController.isAttached) return;
        _sheetController.animateTo(
          _fractionFor(PanelDetent.medium, curr),
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      });
    });

    // A panel surface's bid to move the sheet to a specific detent, e.g. the
    // content-detent action bar asking for room to read comments. Uses the
    // yield path's animate mechanism, clamped to the top entry's supported
    // detents the same way a yield target is.
    ref.listen(panelDetentRequestProvider, (_, requested) {
      if (requested == null) return;
      final stack = ref.read(panelStackProvider);
      if (stack.isEmpty) {
        ref.read(panelDetentRequestProvider.notifier).clear();
        return;
      }
      final top = stack.last;
      final policy = ref.read(panelUxPolicyProvider);
      final target = policy.clampDetent(requested, top.supportedDetents);
      ref.read(panelDetentRequestProvider.notifier).clear();
      _animateAndSettle(target, top);
    });

    ref.listen(panelStackProvider.select((s) => s.isEmpty), (_, isEmpty) {
      if (!isEmpty) return;
      _lastAppliedInsetBottom = 0;
      // During placement (surface active, no panel) the camera centre must equal
      // the geometric screen centre, so insets stay zero. Browse keeps the top
      // inset to hold map attribution below the status bar.
      final active = ref.read(createPostProvider).active;

      _appliedContentInsets = active
          ? EdgeInsets.zero
          : EdgeInsets.only(top: MediaQuery.of(context).padding.top);

      _controller?.updateContentInsets(_appliedContentInsets);
    });

    ref.listen(patinaVectorOverlayProvider, (previous, next) {
      if (!_styleLoaded) return;
      final controller = _controller;
      if (controller == null) return;
      _patinaVectorBinding?.onPublishedFramesChanged(
        controller,
        previous ?? const {},
        next,
      );
    });

    return Scaffold(
      key: const Key('map-screen'),
      body: Stack(
        children: [
          MapLibreMap(
            styleString: styleUrl,
            minMaxZoomPreference: const MinMaxZoomPreference(
              kMinZoom,
              kMaxZoom,
            ),
            initialCameraPosition: const CameraPosition(
              target: LatLng(51.5074, -0.1278),
              zoom: kInitialZoom,
            ),
            myLocationEnabled: widget.showUserLocation,
            myLocationTrackingMode: MyLocationTrackingMode.none,
            trackCameraPosition: true,
            // Replaced by the compass hold-adjust control — the native
            // widget also overlaps the status bar on Android.
            compassEnabled: false,
            scrollGesturesEnabled: !director.locked,
            zoomGesturesEnabled: !director.locked,
            rotateGesturesEnabled: !director.locked,
            tiltGesturesEnabled: !director.locked,
            doubleClickZoomEnabled: !director.locked,
            onMapCreated: _onMapCreated,
            onStyleLoadedCallback: _onStyleLoaded,
            onCameraIdle: _onCameraIdle,
            onCameraMove: _onCameraMove,
            onMapClick: _onMapTap,
          ),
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
                        heroTag: 'viewQuadBands',
                        backgroundColor: _bandsShown
                            ? kCaptureQuadColor
                            : Colors.black54,
                        foregroundColor: Colors.white,
                        onPressed: _toggleViewQuadBands,
                        child: const Icon(Icons.density_medium),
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
                      const SizedBox(height: 8),
                      FloatingActionButton.small(
                        heroTag: 'orderProbe',
                        backgroundColor: _orderProbeActive
                            ? kCaptureQuadColor
                            : Colors.black54,
                        foregroundColor: Colors.white,
                        onPressed: _toggleOrderProbe,
                        child: const Icon(Icons.grid_on),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (!director.locked) ...[
            // Right-handed production default: the column sits on the left
            // screen edge so the precision pull (toward centre) falls under
            // the thumb's natural resting side. Checked against the rest of
            // this Stack for left-edge collisions: the debug HUD (top,
            // full-width) and the filter/create/profile row (bottom:24,
            // centred, ~55px clear of this column's x=16-56 span at its
            // narrowest) don't overlap it; the pin-placement overlays only
            // ever show while this whole column is hidden (director.locked
            // during that surface).
            Positioned(
              left: 16,
              bottom: 100 + MediaQuery.of(context).padding.bottom,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  HoldAdjustControl(
                    key: const Key('control-compass'),
                    icon: CompassGlyph(bearingDegrees: _bearingNotifier),
                    side: HoldAdjustSide.leftEdge,
                    onTap: _resetCompass,
                    onValueChanged: _onCompassDrag,
                    valueFormatter: (v) {
                      final deg = wrapDegrees(v);
                      return '${_cardinalLabel(deg)} ${deg.round()}°';
                    },
                    // Debug aid while tuning the zone thresholds: shows the
                    // active zone and the live pull distance it was selected
                    // from. Turn off before shipping.
                    showZoneLabel: false,
                    config: _compassHoldConfig,
                    getStartValue: () =>
                        _controller?.cameraPosition?.bearing ?? 0.0,
                    onHoldBegin: _onCameraHoldBegin,
                    onHoldEnd: _onCameraHoldEnd,
                  ),
                  const SizedBox(height: 12),
                  HoldAdjustControl(
                    key: const Key('control-pitch'),
                    icon: PitchGlyph(tiltDegrees: _pitchNotifier),
                    side: HoldAdjustSide.leftEdge,
                    onTap: _resetPitch,
                    onValueChanged: _onPitchDrag,
                    valueFormatter: (v) => '${v.round()}°',
                    showZoneLabel: false,
                    config: _pitchHoldConfig,
                    getStartValue: _pitchHoldStart,
                    onHoldBegin: _onCameraHoldBegin,
                    onHoldEnd: _onCameraHoldEnd,
                  ),
                  const SizedBox(height: 12),
                  FloatingActionButton.small(
                    key: const Key('fab-recentre'),
                    heroTag: 'recentre',
                    onPressed: _recentre,
                    child: const Icon(Icons.my_location),
                  ),
                ],
              ),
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
                  FloatingActionButton(
                    key: const Key('fab-create'),
                    heroTag: 'create',
                    onPressed: _fabLoading ? null : _onPinFabTap,
                    child: _fabLoading
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.push_pin),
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
          // ── Pin placement overlays (pixel space) ──────────────────────────
          // Gate on active && panel empty so the overlays hide once compose opens.
          if (active && panelStack.isEmpty) ...[
            IgnorePointer(
              child: Center(
                child: Container(
                  width: _ringRadiusPx * 2,
                  height: _ringRadiusPx * 2,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0x224A90E2),
                    border: Border.all(
                      color: const Color(0x994A90E2),
                      width: 1.5,
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: GestureDetector(
                key: const Key('pin-overlay'),
                behavior: HitTestBehavior.translucent,
                onPanStart: _onNudgeStart,
                onPanUpdate: _onNudgeUpdate,
                onPanEnd: _onNudgeEnd,
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder<Offset>(
                  valueListenable: _pinOffset,
                  builder: (_, off, _) => Transform.translate(
                    offset: off - const Offset(20, 40),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Icon(
                        Icons.location_on,
                        size: 40,
                        color: _dragging
                            ? const Color(0xFFE05C5C)
                            : const Color(0xFFC0392B),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder<Offset?>(
                  valueListenable: _invalidDrop,
                  builder: (_, at, _) => at == null
                      ? const SizedBox.shrink()
                      : Transform.translate(
                          offset: at - const Offset(16, 16),
                          child: const Align(
                            alignment: Alignment.topLeft,
                            child: Icon(
                              Icons.close,
                              size: 32,
                              color: Color(0xFFC0392B),
                            ),
                          ),
                        ),
                ),
              ),
            ),
            if (_placed && !_dragging)
              Positioned(
                left: 0,
                right: 0,
                bottom: 24 + MediaQuery.of(context).padding.bottom,
                child: Center(child: _buildOptionsBar()),
              ),
          ],
          if (panelStack.isNotEmpty && panelStack.last is AuthGateEntry)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => ref.read(panelStackProvider.notifier).pop(),
                child: const ColoredBox(color: Color(0x80000000)),
              ),
            ),
          if (panelStack.isNotEmpty)
            Positioned.fill(
              // Stable key so the sheet stays one element when the gate's scrim
              // sibling toggles — otherwise the index shift rebuilds the sheet
              // and double-attaches the shared _sheetController.
              key: const ValueKey('panel-sheet'),
              child: _buildDraggablePanel(panelStack.last),
            ),
        ],
      ),
    );
  }

  Widget _buildOptionsBar() {
    final submitting = ref.watch(
      createPostProvider.select((s) => s.submitting),
    );
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(28),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: const Key('pin-cancel'),
              tooltip: 'Cancel',
              icon: const Icon(Icons.close),
              onPressed: _cancelCreate,
            ),
            const IconButton(
              tooltip: 'Add photo',
              icon: Icon(Icons.add_a_photo_outlined),
              onPressed: null,
            ),
            IconButton(
              key: const Key('pin-save-draft'),
              tooltip: 'Save draft',
              icon: const Icon(Icons.bookmark_add_outlined),
              onPressed: submitting ? null : _onSaveDraftFromPin,
            ),
            const SizedBox(width: 4),
            FilledButton(
              key: const Key('pin-create-post'),
              onPressed: _onOpenComposePanel,
              child: const Icon(Icons.edit_note),
            ),
          ],
        ),
      ),
    );
  }

  Widget _panelEntry(
    BuildContext context,
    PanelEntry entry,
    ScrollController? scrollController,
  ) {
    final myId = ref.read(authProvider)?.userId ?? '';
    return switch (entry) {
      AuthGateEntry(:final reason, :final isSessionExpired) => GuestGate(
        reason: reason,
        isSessionExpired: isSessionExpired,
        scrollController: scrollController,
      ),
      FriendsEntry() => FriendsScreen(scrollController: scrollController),
      UserSearchEntry() => UserSearchScreen(scrollController: scrollController),
      DraftsEntry() => DraftsScreen(scrollController: scrollController),
      RecentlyDeletedEntry() => RecentlyDeletedScreen(
        scrollController: scrollController,
      ),
      EditProfileEntry() => EditProfileScreen(
        scrollController: scrollController,
      ),
      ProfileEntry() => UserProfileScreen(
        userId: myId,
        scrollController: scrollController,
      ),
      UserProfileEntry(:final userId) => UserProfileScreen(
        userId: userId,
        scrollController: scrollController,
      ),
      ClusterEntry(:final memberIds, :final lat, :final lng) => ClusterPanel(
        memberIds: memberIds,
        lat: lat,
        lng: lng,
        scrollController: scrollController,
      ),
      PostDetailEntry entry => PostDetailPanel(
        entry: entry,
        scrollController: scrollController,
      ),
      CreatePostEntry(:final draft) => _buildComposeForm(
        draft: draft,
        scrollController: scrollController,
      ),
    };
  }

  Widget _buildComposeForm({
    required Post? draft,
    required ScrollController? scrollController,
  }) {
    final cp = ref.read(createPostProvider);
    // Capture the notifier at build time so the deactivate callback holds a
    // direct reference. Calling notifier methods doesn't traverse the Flutter
    // ancestor chain, which would fail if the callback fires during tree teardown.
    final notifier = ref.read(createPostProvider.notifier);

    // Watch only the photo slice so the form rebuilds when the camera returns
    // or the user removes a photo, without triggering on unrelated state changes.
    final (photo: photo, photoCleared: photoCleared) = ref.watch(
      createPostProvider.select(
        (s) => (photo: s.photo, photoCleared: s.photoCleared),
      ),
    );
    final existingImage = draft?.image;
    final hasPhoto = photo != null || (!photoCleared && existingImage != null);

    Widget media = const SizedBox.shrink();
    if (photo != null) {
      media = Image.file(
        File(photo.path),
        fit: BoxFit.contain,
        width: double.infinity,
      );
    } else if (!photoCleared && existingImage != null) {
      media = Image(
        image: ref.watch(postImageResolverProvider)(
          existingImage,
          MediaVariant.postFull,
        ),
        fit: BoxFit.contain,
        width: double.infinity,
        errorBuilder: (context, error, stackTrace) => const SizedBox.shrink(),
      );
    }

    Future<void> capturePhoto() async {
      final capture = ref.read(capturePhotoProvider);
      final file = await capture(context);
      if (file != null) notifier.setPhoto(file);
    }

    return PostComposeForm(
      media: media,
      initialBody: cp.body,
      initialVisibility: cp.visibility,
      // Baseline: had a photo at the moment the surface opened.
      initialHasPhoto: existingImage != null,
      onSaveDraft: _onSaveDraftFromCompose,
      onPublish: _onPublishFromCompose,
      onDiscard: _cancelCreate,
      onDeactivate: (body, vis) {
        notifier.setBody(body);
        notifier.setVisibility(vis);
      },
      // Adjust-pin only for fresh creates; drafts have a locked location.
      onAdjustPin: draft == null ? _onAdjustPin : null,
      isSubmitting: ref.watch(createPostProvider.select((s) => s.submitting)),
      scrollController: scrollController,
      // Camera controls: capture only available on fresh compose, not edit-draft.
      onCapturePhoto: draft == null ? capturePhoto : null,
      hasPhoto: hasPhoto,
      onRemovePhoto: hasPhoto ? notifier.clearPhoto : null,
    );
  }
}

// ── Production GeoJsonSink adapter ────────────────────────────────────────────

class _ControllerGeoJsonSink implements GeoJsonSink {
  _ControllerGeoJsonSink(this._controller);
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
        extentMetres: _cellFitExtentMetres(target),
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
        extentMetres: _cellFitExtentMetres(ghost),
      ),
    );
    await _ref.read(clustersProvider.notifier).whenSettled();
  }

  /// Settles the open drill panel to its medium detent — the harness frames
  /// the drill scene here so more of the map (sub-clusters and ghosts) is
  /// visible above the sheet than at the default (large) opening detent.
  Future<void> settleToMedium() => _settleToMedium();
}
