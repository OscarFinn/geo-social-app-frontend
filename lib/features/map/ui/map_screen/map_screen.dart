import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter/scheduler.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:map_patina/map_patina.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:path_provider/path_provider.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/map_scene_renderer.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart'
    show emptyFc, featureCollection, viewQuadBandFeatures, viewQuadFeature;
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show
        CornerPair,
        kDefaultCandidacyQuadPaddingFactor,
        paddedCandidacyQuad,
        quadFromCornerPairs;
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/engines/mercator.dart'
    show mercatorXFraction, mercatorYFraction;
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/observability/camera_log.dart';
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
import '../../../camera/photo_capture.dart';
import '../../../posts/create_post_provider.dart';
import '../../../posts/paged_posts_provider.dart';
import '../../../posts/ui/compose_media_preview.dart';
import '../../../posts/ui/post_card.dart';
import '../../../posts/ui/post_compose_form.dart';
import '../../../posts/ui/post_detail_panel.dart';
import '../../camera_pitch_stops.dart';
import '../../camera_viewport_provider.dart';
import '../../cluster_bin_provider.dart';
import '../map_layer_style.dart';
import '../../clusters_provider.dart';
import '../../drill_focal_provider.dart';
import '../../map_debug.dart';
import '../../map_debug_readout.dart';
import '../../preview_selection_provider.dart';
import '../../settled_camera_pose_provider.dart';
import '../../view_quad_provider.dart';
import '../../drill_ghosts_provider.dart';
import '../../map_fetch_provider.dart';
import '../../map_scene_provider.dart';
import '../../map_director_provider.dart';
import '../../map_focus_provider.dart';
import '../camera_control_glyphs.dart';
import '../marker/connector_elbow.dart';
import '../cluster_panel.dart';
import '../filter_sheet.dart';
import './compose_marker_preview.dart';
import './geojson_sink.dart';
import './drill_fit.dart';
import './hulls_binding.dart';
import './map_hit_test.dart';
import './marker_group.dart';
import './patina_cells.dart';
import './marker_overlay.dart';
import './marker_overlay_model.dart';
import './style_setup.dart';
import '../marker/marker_frame_images.dart';
import '../../../profile/ui/drafts_screen.dart';
import '../../../profile/ui/edit_profile_screen.dart';
import '../../../social/ui/friends_screen.dart';
import '../../../profile/ui/recently_deleted_screen.dart';
import '../../../social/ui/user_search_screen.dart';
import '../../../social/ui/user_profile_screen.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/auth/ui/guest_gate.dart';

part 'camera.dart';
part 'pin_capture.dart';

/// Margin between the pin-placement ring and the shorter screen edge, so the
/// 50 m circle fills most of the view with a little breathing room.
const _pinRingMarginPx = 24.0;

/// The attribution button's distance from the trailing map edge, logical px.
/// Bottom uses the FAB row's own margin instead (see its Positioned) so the
/// two sit on one line.
const _kAttributionRightMargin = 16.0;

/// Every layer a marker is made of — the card, the connector running to its
/// ground point, and the dot at that point. Hidden as a set by the debug
/// marker toggle, since leaving any one of them drawn still obscures the
/// bands underneath.
const _kMarkerLayers = [
  kMarkerDotLayer,
  kConnectorLayer,
  kConnectorPointerLayer,
  kCardLayer,
];

/// How many slices the debug view quad is cut into, and how strongly they
/// paint. Ten bands make each one a clean tenth of the quad's depth, so a
/// priority zone can be read straight off as a fraction. Tunable.
const kViewQuadBandCount = 10;

/// How long the invalid-drop "X" lingers on the map after a release outside
/// the ring.
const _invalidDropFlash = Duration(milliseconds: 800);

/// Placement pin glyph size, logical px.
const _kPinGlyphSize = 40.0;

/// How far down its own box the pin glyph's point sits, as a fraction of
/// [_kPinGlyphSize]. Material's `location_on` leaves clear space below the
/// point, so anchoring at the box's bottom edge floats the pin above the
/// spot it marks. Tune on device.
const _kPinGlyphTipFraction = 0.92;

/// Placement ring stroke, logical px. Heavy enough to cover the seam where
/// the pin meets the ring at the top of the circle.
const _kPinRingStrokeWidth = 3.0;

/// Tolerances for "the camera already is the placement framing", the check
/// that keeps [_PinCaptureSection._flyToPlacementFraming] from waiting on a
/// settle the engine has no reason to emit. Sized to be tighter than any
/// difference a user could see and looser than float noise: 1e-7 degrees is
/// roughly a centimetre of ground.
const _kPlacementLatLngEpsilon = 1e-7;
const _kPlacementZoomEpsilon = 1e-3;
const _kPlacementPitchEpsilonDegrees = 1e-3;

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
/// corners: the ground/screen pairs [viewQuadProvider] publishes, and the
/// lat/lng bounding box the cull providers key on — both come from the same
/// unproject call, so they can never disagree about which settle produced
/// them.
typedef _CornerCapture = ({List<CornerPair> pairs, ViewportBounds bounds});

// ── Camera hold-adjust ──────────────────────────────────────────────────────
// Feel tunables for the pitch, zoom and compass hold-adjust controls (see
// core/widgets/hold_adjust_control.dart).

/// Shared precision-zone table, keyed on pull distance from the press point.
/// The 1x zone has to outrun the rail, so a thumb resting just past it is
/// still at full sensitivity. Tunable.
const _kHoldAdjustZones = [
  HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
  HoldAdjustZone(thresholdPx: 90, multiplier: 0.5, label: '0.5x'),
  HoldAdjustZone(thresholdPx: 180, multiplier: 0.25, label: '0.25x'),
  HoldAdjustZone(thresholdPx: 270, multiplier: 0.125, label: '0.125x'),
];

/// Pitch's full range over logical px's of drag. Tunable.
const _kPitchHoldSensitivity = 60.0 / 120.0;

/// Zoom's full range over logical px's of drag. Tunable.
const _kZoomHoldSensitivity = (kMaxZoom - kMinZoom) / 360.0;

/// One full turn over logical px's of drag. Tunable.
const _kBearingHoldSensitivity = 360.0 / 180.0;

/// Number of poses a pitch tap cycles through. Tunable.
const _kPitchStopCount = 3;

/// Tilt is never shown as a number, so the poses are free to be the
/// perceptually even ones rather than round degrees.
final _pitchStops = pitchStopsDegrees(
  count: _kPitchStopCount,
  maxTiltDegrees: kPitchGlyphMaxTiltDegrees,
);

/// An even ruler, deliberately unrelated to [_pitchStops] — the rail is a
/// continuous control, where the tap's poses are unevenly spaced. Tunable.
const _kPitchMinorTickValue = 5.0;
const _kPitchMajorTickValue = 20.0;

/// Majors on the whole zoom levels, the grain the tile pyramid steps at.
/// Tunable.
const _kZoomMinorTickValue = 0.25;
const _kZoomMajorTickValue = 1.0;

/// Majors on the compass points, matching the cardinal readout. Tunable.
const _kBearingMinorTickValue = 15.0;
const _kBearingMajorTickValue = 45.0;

final _pitchHoldConfig = HoldAdjustConfig(
  baseSensitivity: _kPitchHoldSensitivity,
  zones: _kHoldAdjustZones,
  range: const ClampedRange(0, 60),
  minorTickValue: _kPitchMinorTickValue,
  majorTickValue: _kPitchMajorTickValue,
);

final _zoomHoldConfig = HoldAdjustConfig(
  baseSensitivity: _kZoomHoldSensitivity,
  zones: _kHoldAdjustZones,
  range: const ClampedRange(kMinZoom, kMaxZoom),
  minorTickValue: _kZoomMinorTickValue,
  majorTickValue: _kZoomMajorTickValue,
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
/// a drill fits the camera to. [MarkerCluster.hull] is always convexHull's
/// raw output (never empty — every cell has >= 1 member), and the farthest
/// member from any point is always a hull vertex, so looping over it against
/// [MarkerCluster.centroid] is exact whatever the vertex count — true real-
/// coordinate geometry, never the display-inflated ring `hulls_binding.dart`
/// draws.
double cellFitExtentMetres(MarkerCluster c) {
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
  const MapScreen({
    super.key,
    this.onMapReadyForTest,
    this.onTestHooksReady,
    this.showUserLocation = true,
    this.cacheDirResolver,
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
  // ignore: invalid_use_of_visible_for_testing_member
  final void Function(MapScreenTestHooks hooks)? onTestHooksReady;

  /// Test seam: set false to suppress the user-location layer and its native
  /// permission request, so a screenshot run needs no location grant and no
  /// system dialog appears over the map. Always true in production.
  @visibleForTesting
  final bool showUserLocation;

  /// Test seam: overrides how the engine's tile cache directory is
  /// resolved, so a widget test never touches path_provider's platform
  /// channel. Null (production default) falls back to
  /// [_defaultCacheDirResolver].
  @visibleForTesting
  final CacheDirResolver? cacheDirResolver;

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  MapLibreMapController? _controller;
  bool _styleLoaded = false;
  MapSceneRenderer? _renderer;

  /// Pushes each scene's clusters/ghosts to the engine's native hull
  /// surface (`setHulls`/`setHullStyles`) — independent of [_renderer]'s
  /// GeoJSON pipeline and its [_styleLoaded] gate, since `MapPatina` has no
  /// style-load event for that gate to ever satisfy.
  final _hullsBinding = HullsBinding();

  /// Reaches the mounted [MapPatina]'s state — the camera write path
  /// ([MapPatinaState.setCamera]/[setInsets]) and the pose/settledPose
  /// listenables this screen's camera plumbing subscribes to (see
  /// `camera.dart`'s `_ensureMapPatinaListenersAttached`).
  final _mapPatinaKey = GlobalKey<MapPatinaState>();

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

  /// Whether the view quad's band slices are drawn. Off by default — they
  /// cover the ground the markers stand on, so they're for reading pitch
  /// against, not for leaving on.
  bool _bandsShown = false;

  /// Whether the whole marker stack is hidden, so the bands underneath can be
  /// read without cards standing on them.
  bool _markersHidden = false;
  // Composed once and reused across every style (re)load — none of its
  // inputs change at runtime, only the registration calls need repeating.
  Future<MarkerFrameImageSet>? _markerFrameImagesFuture;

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

  /// Pose the camera held before placement opened, restored when the surface
  /// closes. Null once consumed, or whenever no engine was live to read one.
  MapPose? _preCaptureCamera;

  /// Whether the camera has arrived at the placement framing. The pin, ring
  /// and options bar stay off screen until it has — they are pixel geometry
  /// read against [_placementZoom]/[_placementBearing], which only describe
  /// the map once the ease lands.
  bool _placementSettled = false;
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

  // ── Panel sheet ────────────────────────────────────────────────────────────

  final _sheetController = DraggableScrollableController();
  double _lastAppliedInsetBottom = 0;
  double _lastAppliedInsetTop = 0;

  // The insets actually applied to the controller. The camera centres on the
  // middle of the inset-reduced area, so a projection that ignores them is
  // offset by half the panel height.
  EdgeInsets _appliedContentInsets = EdgeInsets.zero;

  /// Whether the camera has arrived at the framing the compose marker
  /// preview is drawn against -- the compose surface's own
  /// [_placementSettled], armed and un-gated the same way (see
  /// [_applyPanelInsets] and [_onSettledPoseChanged]).
  bool _composeSettled = false;

  /// Live caption text, fed by the compose form's `onBodyChanged` and handed
  /// to [ComposeMarkerPreview] as a [ValueListenable] -- typing never writes
  /// to `createPostProvider` (see that provider's own doc on `body`).
  final _composeBody = ValueNotifier<String>('');

  /// The connector layer's runtime — geometry solving, publish sequencing
  /// and reveal timing all live on this, off the controller/selection/inset
  /// closures below.
  late final MarkerGroup _markerGroup;

  // True once the camera has settled from its last move — default true
  // since nothing has moved it yet, so the style-loaded/selection-ready
  // publish (see _onStyleLoaded) isn't held hostage to an idle event that
  // may never come before the user's first gesture.
  bool _cameraSettled = true;

  // Pose _onPoseChanged last saw, updated every call — read back on the
  // settled->moving flip to log what actually moved (see cameraLog's
  // recordCameraBusy call there). Null until the first pose tick.
  MapPose? _lastObservedPose;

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

  /// Forwards to [setState] for the `camera.dart`/`pin_capture.dart`
  /// extensions: `setState` is `@protected` on [State], so the analyzer
  /// rejects a direct call from an extension method even though the receiver
  /// is this exact state.
  void _setState(VoidCallback fn) => setState(fn);

  // ── Map lifecycle ──────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _cacheDirFuture = (widget.cacheDirResolver ?? _defaultCacheDirResolver)();
    _markerGroup = MarkerGroup(
      controller: () => _controller,
      selectedClusters: () => ref.read(previewSelectionProvider),
      contentInsets: () => _appliedContentInsets,
      devicePixelRatio: () => MediaQuery.of(context).devicePixelRatio,
    );
    _sheetController.addListener(_onSheetSizeChanged);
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
    _sheetController.dispose();
    _pitchNotifier.dispose();
    _distNotifier.dispose();
    _bearingNotifier.dispose();
    _zoomNotifier.dispose();
    _pinOffset.dispose();
    _invalidDrop.dispose();
    _composeBody.dispose();
    _invalidDropTimer?.cancel();
    _noProjections.dispose();
    _markerGroup.dispose();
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
      // Dismissing an edit-draft ends the surface outright — it has no
      // placement to return to, and a bare collapse would leave
      // createPostProvider active with no panel, which the director reads
      // as a placement return against anchors that were never set.
      final stack = ref.read(panelStackProvider);
      final top = stack.isEmpty ? null : stack.last;
      if (top case CreatePostEntry(:final draft) when draft != null) {
        _writeOutsideBuild(_cancelCreate);
      } else {
        _writeOutsideBuild(
          () => ref.read(panelStackProvider.notifier).collapse(),
        );
      }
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
          _reframeToFocal(d, fraction);
        } else {
          _applyPanelInsets(fraction);
        }
        break;
      }
    }
  }

  /// Reserves extra top headroom, on top of the ordinary bottom/detent
  /// inset, whenever the compose surface is on top -- see
  /// [kComposeMarkerHeadroomPx]. Composing also re-centres the camera on
  /// every genuine change here: the engine's own idea of "centred" moves
  /// with the insets it's given, so a write that only changed insets, with
  /// no fresh camera call to match, would leave a settle event reporting
  /// itself arrived against a centre that already moved out from under it.
  void _applyPanelInsets(double fraction) {
    final composing = ref.read(panelStackProvider).lastOrNull is CreatePostEntry;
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
    // The whole screen, keyboard included: a panel holds its height while
    // the keyboard is up. Whatever must clear the keyboard pads itself.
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
          // Below its smallest detent the sheet is mid-dismissal: content holds
          // that detent's layout and clips, so fixed-height rows don't overflow
          // while collapsing. Per-entry, since post detail's content detent
          // must not be forced up to medium.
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
                  onGrabberDragUpdate: _onGrabberDragUpdate,
                  onGrabberDragEnd: _onGrabberDragEnd,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // patina-migration: phase 1 (camera) rewires this — MapPatina's mount has
  // no onMapCreated callback, so the controller/renderer/binding it used to
  // set up here never run; _controller stays null forever until then.
  // ignore: unused_element
  void _onMapCreated(MapLibreMapController controller) {
    _controller = controller;
    _renderer = MapSceneRenderer(
      ControllerGeoJsonSink(controller),
      hullRingStepFraction: kMapLayerStyle.clusterHullRingStepFraction,
      hullRingOuterColor: kMapLayerStyle.clusterHullRingOuterColor,
      hullRingInnerColor: kMapLayerStyle.clusterHullRingInnerColor,
      hullRingSpanBands: kMapLayerStyle.clusterHullRingSpanBands,
    );
    // Feature taps route through app-side hit-testing now (map_hit_test.dart)
    // — no plugin `onFeatureTapped` callback left to wire here.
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
    _reframeToFocal(PanelDetent.medium, fraction);
  }

  /// [build]'s outer gesture-lock GestureDetector's tap entry, mounted only
  /// while the map is locked (see [build]) — so it owns the whole gesture or
  /// none of it, and cannot double-dispatch one alongside [MapPatina]'s own
  /// `onTap`. Deliberately unguarded: whichever path received the pointer
  /// down must finish the tap even if the lock flips mid-gesture.
  void _onLockedMapTapUp(TapUpDetails details) {
    _onMapPatinaTap(details.localPosition);
  }

  /// Resolves [localPosition] against the live/ghost cluster sets via
  /// [hitTestMapTap], then dispatches on the hit kind — one entry point for
  /// every tap regardless of source (see [build]'s gesture-lock wrapper for
  /// why there are two callers). A no-op with no live engine or pose yet
  /// ([_resolveMapTapHit] returns null) — nothing is on screen to have been
  /// tapped.
  void _onMapPatinaTap(Offset localPosition) {
    final hit = _resolveMapTapHit(localPosition);
    if (hit == null) return;
    switch (hit) {
      case LiveClusterHit(:final cluster):
        // Content isn't rendered while the create-post surface is active, so
        // a stale geometric hit against it must still be swallowed here —
        // mirrors the old callback's guard, which ran before any layer check.
        if (ref.read(createPostProvider).active) return;
        _dispatchLiveClusterHit(cluster);
      case GhostClusterHit(:final cluster):
        if (ref.read(createPostProvider).active) return;
        _dispatchGhostClusterHit(cluster);
      case NoMapHit():
        // kFarLayer has no hit-test branch — a tap on a far cell falls
        // through to bare-map, matching today's behaviour (the layer has
        // never had a dispatch branch). A future far-cell tap-reveal must
        // apply the same inside-500m mask the scene already renders under
        // (map_scene_provider.dart's farBeyondDisc/kNearRadius), or a masked
        // (unrendered) cell would answer a tap nothing was actually drawn at.
        _onMapTap();
    }
  }

  /// Unprojects [localPosition] to ground coordinates, then runs
  /// [hitTestMapTap] against [_hullsBinding]'s last pushed shapes — the
  /// drawn geometry is the hit geometry by construction, so no camera
  /// projection or separate cluster lookup is needed here any more, only
  /// the unproject call.
  MapTapHit? _resolveMapTapHit(Offset localPosition) {
    final state = _mapPatinaKey.currentState;
    if (state == null) return null;
    final unprojected = state.unprojectPoints(
      Float64List.fromList([localPosition.dx, localPosition.dy]),
    );
    if (unprojected == null || unprojected.isEmpty) return null;

    return hitTestMapTap(
      tapLat: unprojected[1],
      tapLng: unprojected[0],
      pushed: _hullsBinding.lastPush,
    );
  }

  void _dispatchLiveClusterHit(MarkerCluster cluster) {
    final pose = _mapPatinaKey.currentState?.pose.value;
    cameraLog.recordDrillTap(
      kind: 'live',
      seedId: cluster.seed.id,
      memberCount: cluster.memberIds.length,
      poseLat: pose?.lat,
      poseLng: pose?.lng,
      poseZoom: pose?.zoom,
      poseBearing: pose?.bearing,
      posePitch: pose?.pitch,
    );
    final pos = ref.read(locationProvider).value;
    if (pos == null) return;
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
        extentMetres: cellFitExtentMetres(cluster),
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
  }

  void _dispatchGhostClusterHit(MarkerCluster ghost) {
    final pose = _mapPatinaKey.currentState?.pose.value;
    cameraLog.recordDrillTap(
      kind: 'ghost',
      seedId: ghost.seed.id,
      memberCount: ghost.memberIds.length,
      poseLat: pose?.lat,
      poseLng: pose?.lng,
      poseZoom: pose?.zoom,
      poseBearing: pose?.bearing,
      posePitch: pose?.pitch,
    );
    final pos = ref.read(locationProvider).value;
    if (pos == null) return;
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
  void _onMapTap() {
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
    _reframeToFocal(target, fraction);
  }

  /// Live-updates the sheet's size as the pull tab is dragged, converting
  /// the frame's pixel delta with the same [DraggableScrollableController]
  /// pixel↔size math a direct sheet drag uses internally. Wired straight to
  /// the controller, so it moves the sheet from any list scroll position —
  /// unlike the list's own scroll-edge handoff, which only engages once the
  /// list is scrolled to its top.
  void _onGrabberDragUpdate(double deltaDy) {
    if (!_sheetController.isAttached) return;
    final target =
        (_sheetController.size - _sheetController.pixelsToSize(deltaDy)).clamp(
          0.0,
          1.0,
        );
    _sheetController.jumpTo(target);
  }

  /// Snaps to the nearest supported detent on release: [DraggableScrollableController.jumpTo]
  /// leaves `hasDragged` false, so the sheet's own built-in snap never fires
  /// for this gesture. Picks the nearest of the top entry's supported
  /// detents by fraction distance and lands on it via [_animateAndSettle],
  /// the same landing path every other programmatic sheet move uses.
  void _onGrabberDragEnd() {
    if (!_sheetController.isAttached) return;
    final stack = ref.read(panelStackProvider);
    if (stack.isEmpty) return;
    final top = stack.last;
    final current = _sheetController.size;

    var nearest = top.supportedDetents.first;
    var nearestDistance = (_fractionFor(nearest, top) - current).abs();
    for (final detent in top.supportedDetents.skip(1)) {
      final distance = (_fractionFor(detent, top) - current).abs();
      if (distance < nearestDistance) {
        nearest = detent;
        nearestDistance = distance;
      }
    }
    _animateAndSettle(nearest, top);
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

  /// Eases to [debouncedFocalClusterIdProvider]'s current cluster centroid,
  /// lat/lng only. A no-op with no rested focal cluster, or one no longer
  /// in [clustersProvider].
  void _panToFocalCluster() {
    final clusterId = ref.read(debouncedFocalClusterIdProvider);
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

  // patina-migration: superseded across phases 3 (hulls), 4 (markers) and 5
  // (patina cells) — MapPatina has no style-load event (no maplibre style
  // URL, see setStyle/setBaseColor in map_patina's own bindings), so each
  // phase's own revival replaces a slice of what this used to set up rather
  // than reviving this callback itself. The first-fix camera centring this
  // function used to also do on style load moved to camera.dart's
  // _maybeCentreOnUser (phase 1) — not part of what remains here.
  // ignore: unused_element
  Future<void> _onStyleLoaded() async {
    final c = _controller;
    if (c == null) return;

    try {
      final markerFrameImages = await (_markerFrameImagesFuture ??=
          composeMarkerFrameImages(
            scale: MediaQuery.of(context).devicePixelRatio,
          ));
      await setUpMapStyle(
        c,
        frameImages: markerFrameImageList(markerFrameImages),
        connectorImages: await composeConnectorImageSet(
          scale: _markerGroup.connectorImageScale,
        ),
        connectorLayer: _markerGroup.connectorLayerProperties(),
        connectorPointerLayer: _markerGroup.connectorPointerLayerProperties(),
      );

      // Style load awaits real image composition before reaching here, so
      // the screen can be gone by now.
      if (mounted) {
        setState(() => _styleLoaded = true);
        final scene = ref.read(mapSceneProvider);
        _renderer?.apply(scene);
        // A style reload re-adds every layer visible, so a toggle held across
        // one would silently come back on.
        if (kMapDebug && _markersHidden) unawaited(_applyMarkerVisibility());
        // Covers the ordering the previewSelectionProvider listener (in
        // build()) can't: a selection that resolved before style load
        // finished never fires a further change for that listener to catch,
        // so without this the first settle would have no lines until some
        // later selection change or camera nudge.
        if (!_firstConnectorsPublished &&
            _connectorsSettled &&
            ref.read(previewSelectionProvider).isNotEmpty) {
          _tryPublishConnectors();
        }
      }
    } catch (e, st) {
      debugPrint('[STYLE] ERROR: $e\n$st');
    }
  }

  // ── Connectors ─────────────────────────────────────────────────────────────

  /// Republishes against the controller's current pose — the trigger both
  /// [_onStyleLoaded] and the [previewSelectionProvider] listener share. A
  /// no-op before the controller has ever reported one (nothing to project
  /// against yet); marks the first-publish gate satisfied either way so
  /// [_onStyleLoaded]'s own check never fires the special case twice.
  void _tryPublishConnectors() {
    final pos = _controller?.cameraPosition;
    if (pos == null) return;
    _firstConnectorsPublished = true;
    _markerGroup.publish(pos, MediaQuery.of(context).size);
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final panelStack = ref.watch(panelStackProvider);
    // Debug HUD readout — physical dist, cluster bin (the clustering key),
    // pitch, cluster count.
    final clusterBin = ref.watch(clusterBinProvider);
    final clusterCount = ref.watch(clustersProvider).length;
    final quadSplit = ref.watch(viewQuadSplitProvider);
    final createPost = ref.watch(createPostProvider);
    final active = createPost.active;
    final director = ref.watch(mapDirectorProvider);
    final debouncedFocalClusterId = ref.watch(debouncedFocalClusterIdProvider);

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
      next.whenData((_) => _maybeCentreOnUser());
    });

    ref.listen(locationProvider, (_, next) {
      next.whenData(_feedLocationFix);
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
      if (!_styleLoaded) return;
      _renderer?.apply(scene);
    });

    // Pre-mask far cells, not the scene's disc-masked slice: patina renders
    // everywhere. The engine re-applies its own last-set cells across engine
    // recreation, so only a genuine change needs pushing here.
    ref.listen(mapDataProvider.select((s) => s.far), (_, far) {
      _mapPatinaKey.currentState?.setPatinaCells(patinaCellsFor(far));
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
      // pinLat is exposed only while composing, and returnOnClose only while
      // the surface is open at all — so the pair distinguishes compose from
      // placement without a second flag saying the same thing.
      final wasComposing = prev != null && prev.pinLat != null;
      final nowPlacing = director.returnOnClose && director.pinLat == null;
      if (wasComposing && nowPlacing) {
        // Zero insets before the isEmpty listener fires to avoid a redundant call.
        _lastAppliedInsetBottom = 0;
        _lastAppliedInsetTop = 0;
        _appliedContentInsets = EdgeInsets.zero;
        _mapPatinaKey.currentState?.setInsets(EdgeInsets.zero);
        // Same write, and the same settle gate, as opening placement — the
        // overlay resumes on the preserved _pinOffset once the camera lands.
        _flyToPlacementFraming();
        return;
      }

      // Transition: active → inactive (cancel/save/publish). The provider cleared
      // state; the director flips returnOnClose false — animate the camera back.
      if ((prev?.returnOnClose ?? false) && !director.returnOnClose) {
        final cam = _preCaptureCamera;
        _preCaptureCamera = null;
        if (cam != null) {
          // Every field: placement flattened the pitch, so restoring
          // position alone would leave the viewing angle behind.
          _mapPatinaKey.currentState?.setCamera(
            lng: cam.lng,
            lat: cam.lat,
            zoom: cam.zoom,
            bearing: cam.bearing,
            pitch: cam.pitch,
            ease: _kCameraEaseDuration,
          );
        }
      }

      if (director.focalLat != null &&
          director.focalLng != null &&
          (director.focalLat != prev?.focalLat ||
              director.focalLng != prev?.focalLng ||
              director.focalExtentMetres != prev?.focalExtentMetres)) {
        _reframeToFocal(
          ref.read(panelDetentProvider),
          _fractionForCurrentDetent(),
        );
      }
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
    ref.listen(debouncedFocalClusterIdProvider, (prev, next) {
      if (next == null || next == prev) return;
      if (ref.read(panelDetentProvider) != PanelDetent.large) return;
      _panToFocalCluster();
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
      if (top is CreatePostEntry) {
        // Seeds the preview's live caption from whatever createPostProvider
        // already holds -- the draft's own body just above, or a fresh
        // create's carried-over body from an earlier adjust-pin round trip.
        _composeBody.value = ref.read(createPostProvider).body;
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
      _lastAppliedInsetTop = 0;
      // During placement (surface active, no panel) the camera centre must equal
      // the geometric screen centre, so insets stay zero. Browse keeps the top
      // inset to hold map attribution below the status bar.
      final active = ref.read(createPostProvider).active;

      _appliedContentInsets = active
          ? EdgeInsets.zero
          : EdgeInsets.only(top: MediaQuery.of(context).padding.top);

      _mapPatinaKey.currentState?.setInsets(_appliedContentInsets);
    });

    // The compose marker preview's own inputs -- mirrors _buildComposeForm's
    // hasPhoto switch exactly, so the panel and the preview never disagree
    // about which form is showing.
    final composeEntry = panelStack.isEmpty ? null : panelStack.last;
    final composing = composeEntry is CreatePostEntry;
    final composeDraft = composeEntry is CreatePostEntry
        ? composeEntry.draft
        : null;
    final composeExistingImage = composeDraft?.image;
    final composeHasPhoto =
        createPost.photo != null ||
        (!createPost.photoCleared && composeExistingImage != null);
    final composePhotoFile = createPost.photo;
    final composePhotoProvider =
        (createPost.photo == null &&
            !createPost.photoCleared &&
            composeExistingImage != null)
        ? ref.watch(postImageResolverProvider)(
            composeExistingImage,
            MediaVariant.postFull,
          )
        : null;

    return Scaffold(
      key: const Key('map-screen'),
      // The keyboard moves neither the map nor the panel over it; inputs
      // that must clear it pad against the inset themselves.
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          // patina-migration: the engine mount itself. cacheDir must be a
          // resolved filesystem path before MapPatina can construct (it's a
          // required, non-nullable constructor param) so the slot stays
          // empty for the one platform-channel round trip path_provider
          // takes — invisible in practice. Style/marker handlers below are
          // neutralised per their own comments, revived phase by phase.
          //
          // Gesture lock: a blanket IgnorePointer disables every map gesture
          // at once while director.locked is true — no per-gesture
          // granularity at this layer, unlike the old plugin's per-gesture
          // `*GesturesEnabled` flags (which left `onMapClick` live regardless
          // of lock state). A locked surface can still expect a tap: a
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
                    onTap: _onMapPatinaTap,
                  );
                },
              ),
            ),
          ),
          // Ground dots only (Job 1 of the marker migration) — the card and
          // connector layers mount here in later jobs, inside the same
          // overlay. IgnorePointer keeps tap authority with MapPatina.onTap
          // above; the dots track [MapPatinaState.projections] directly, no
          // rebuild on this screen per frame.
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
              ),
            ),
          ),
          // The compose surface's own marker, standing in for the pin during
          // fresh compose and edit-draft alike — a sibling of the overlay
          // above, deliberately outside its content-opacity fade: it isn't
          // faded and isn't a real marker.
          if (composing)
            ComposeMarkerPreview(
              insets: _appliedContentInsets,
              settled: _composeSettled,
              body: _composeBody,
              hasPhoto: composeHasPhoto,
              photoFile: composePhotoFile,
              photoProvider: composePhotoProvider,
            ),
          // The placeholder puck: topmost map content, above the marker
          // overlay and the compose preview alike, and — unlike either —
          // outside the content-opacity fade above: it stays visible across
          // browse, placement and compose. Cone under dot (adjacent Stack
          // entries — the cone is free to re-slot, even engine-side, without
          // an app-side change). Package-owned and self-updating off
          // MapPatinaState.locationPuckVertices; this screen only feeds
          // setLocation (see camera.dart's _feedLocationFix) and mounts both
          // parts.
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
                    getStartValue: _bearingHoldStart,
                    onHoldBegin: _onCameraHoldBegin,
                    onHoldEnd: _onCameraHoldEnd,
                  ),
                  const SizedBox(height: 12),
                  HoldAdjustControl(
                    key: const Key('control-zoom'),
                    icon: ZoomGlyph(
                      zoom: _zoomNotifier,
                      minZoom: kMinZoom,
                      maxZoom: kMaxZoom,
                    ),
                    side: HoldAdjustSide.leftEdge,
                    onTap: _resetZoom,
                    onValueChanged: _onZoomDrag,
                    valueFormatter: (v) => 'z${v.toStringAsFixed(1)}',
                    showZoneLabel: false,
                    config: _zoomHoldConfig,
                    getStartValue: _zoomHoldStart,
                    onHoldBegin: _onCameraHoldBegin,
                    onHoldEnd: _onCameraHoldEnd,
                  ),
                  const SizedBox(height: 12),
                  HoldAdjustControl(
                    key: const Key('control-pitch'),
                    icon: PitchGlyph(tiltDegrees: _pitchNotifier),
                    side: HoldAdjustSide.leftEdge,
                    onTap: _cyclePitch,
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
          // Tile credit disclosure. Always mounted, on the FAB row's own
          // bottom line -- an open panel sheet (last in this Stack) covers
          // it on its own, so there's no visibility state to manage here.
          Positioned(
            right: _kAttributionRightMargin,
            bottom: 24 + MediaQuery.of(context).padding.bottom,
            child: const AttributionButton(),
          ),
          // ── Pin placement overlays (pixel space) ──────────────────────────
          // Gate on active && panel empty so the overlays hide once compose
          // opens, and on the placement settle so nothing draws against a
          // camera still flying to the framing (see [_placementSettled]).
          if (active && panelStack.isEmpty && _placementSettled) ...[
            IgnorePointer(
              child: Center(
                child: Container(
                  key: const Key('pin-ring'),
                  width: _ringRadiusPx * 2,
                  height: _ringRadiusPx * 2,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color.fromARGB(36, 0, 207, 166),
                    border: Border.all(
                      color: const Color.fromARGB(239, 0, 196, 157),
                      width: _kPinRingStrokeWidth,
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
                    offset:
                        off -
                        const Offset(
                          _kPinGlyphSize / 2,
                          _kPinGlyphSize * _kPinGlyphTipFraction,
                        ),
                    child: Align(
                      alignment: Alignment.topLeft,
                      // Provisional: white is what the map's own objects
                      // already use. The glyph itself is undesigned.
                      child: const Icon(
                        Icons.location_on,
                        size: _kPinGlyphSize,
                        color: Color(0xFFFFFFFF),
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
      media = ComposeMediaPreview(image: FileImage(File(photo.path)));
    } else if (!photoCleared && existingImage != null) {
      media = ComposeMediaPreview(
        image: ref.watch(postImageResolverProvider)(
          existingImage,
          MediaVariant.postFull,
        ),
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
      onBodyChanged: (body) => _composeBody.value = body,
      // Adjust-pin only for fresh creates; drafts have a locked location.
      onAdjustPin: draft == null ? _onAdjustPin : null,
      isSubmitting: ref.watch(createPostProvider.select((s) => s.submitting)),
      // Camera controls: capture only available on fresh compose, not edit-draft.
      onCapturePhoto: draft == null ? capturePhoto : null,
      hasPhoto: hasPhoto,
      onRemovePhoto: hasPhoto ? notifier.clearPhoto : null,
      scrollController: scrollController,
    );
  }
}
