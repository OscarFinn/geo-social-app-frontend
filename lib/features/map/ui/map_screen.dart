import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter/scheduler.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/clustering/convex_hull.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/map_scene_renderer.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/utils/geo_utils.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/navigation/panel_region.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import '../../camera/photo_capture.dart';
import '../../posts/create_post_provider.dart';
import '../../posts/paged_posts_provider.dart';
import '../../posts/ui/post_card.dart';
import '../../posts/ui/post_compose_form.dart';
import '../../posts/ui/post_detail_panel.dart';
import '../cluster_bin_provider.dart';
import '../clusters_provider.dart';
import '../drill_ghosts_provider.dart';
import '../map_fetch_provider.dart';
import '../map_scene_provider.dart';
import '../map_director_provider.dart';
import '../map_focus_provider.dart';
import '../map_sort_provider.dart';
import '../top_cluster.dart';
import './cluster_panel.dart';
import './filter_sheet.dart';
import '../../profile/ui/drafts_screen.dart';
import '../../profile/ui/edit_profile_screen.dart';
import '../../social/ui/friends_screen.dart';
import '../../profile/ui/recently_deleted_screen.dart';
import '../../social/ui/user_search_screen.dart';
import '../../social/ui/user_profile_screen.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/auth/ui/guest_gate.dart';

// Margin between the pin-placement ring and the shorter screen edge, so the
// 50 m circle fills most of the view with a little breathing room.
const _pinRingMarginPx = 24.0;
// How long the invalid-drop "X" lingers on the map after a release outside the ring.
const _invalidDropFlash = Duration(milliseconds: 800);
// Opacity step for the ghost cluster layer (docs/ux-guidelines.md §8: "dim,
// don't hide") — dim enough to read as background context, not another
// interactive layer. Tunable.
const _ghostClusterOpacity = 0.35;

// Breathing room around a drill's extent circle when the camera fits it, so
// members at the very edge of the spread aren't flush against the band edge.
// Tunable.
const _kDrillFitPaddingFactor = 1.4;
// Floor under the extent a drill fit frames to — the effective zoom clamp: a
// tiny or single-post cluster (extentMetres == 0) fits as though it had this
// spread, instead of the camera slamming to its closest possible zoom.
// Tunable.
const _kDrillFitFloorMetres = 20.0;

// Interim (measurement-harness) gate on the drill-in zoom fit: while false,
// a drill only pans, never zooms — keeps browse zoom so ghost cells stay
// on-screen and tappable during drill exploration, instead of the camera
// slamming in on a tight cluster with no way back to its siblings.
const _kDrillFitZoomEnabled = false;

// Debug-only: draws each live/ghost cluster's true member-hull footprint as
// a translucent fill beneath the marker layers, so gerrymandered shapes are
// visible under any clustering system (keyed on memberIds, not seed
// position). Off unless the harness passes --dart-define=DEBUG_HULLS=true.
const kDebugClusterHulls = bool.fromEnvironment('DEBUG_HULLS');

// Per-cluster colour cycle for the debug hull overlay, indexed by cluster
// position so adjacent cells stay visually distinct. Opaque here: the fill
// layer drops it to translucent via fillOpacity while the outline layer uses
// it at full strength for a hard boundary edge. Collapse to a single-entry
// list for one flat colour.
const _kDebugHullColors = [
  'rgb(224, 92, 92)',
  'rgb(74, 144, 226)',
  'rgb(80, 200, 120)',
  'rgb(240, 200, 80)',
  'rgb(155, 89, 182)',
  'rgb(64, 200, 200)',
];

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

  /// Test seam: called once with a [MapScreenTestHooks] bound to this
  /// screen's state, alongside [onMapReadyForTest] — lets an integration
  /// test drive a drill programmatically instead of through native-map
  /// hit-testing, which real feature taps don't route through reliably on
  /// the platform view. Never set in production.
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

class _MapScreenState extends ConsumerState<MapScreen> {
  MapLibreMapController? _controller;
  bool _styleLoaded = false;
  MapSceneRenderer? _renderer;

  final _pitchNotifier = ValueNotifier<double>(0.0);
  // Debug HUD only — the physical camera distance (cameraDistanceMetres),
  // not the cluster bin model's effectiveDistanceMetres.
  final _distNotifier = ValueNotifier<double>(0.0);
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
  CameraPosition? _preCaptureCamera;
  // Pitch/bearing snapshotted when a cluster panel opens (drill-in is always
  // birdseye), restored on close. Position/zoom are left as the panel leaves
  // them — cluster panels "stay" on close, only the viewing angle reverts.
  CameraPosition? _preClusterCamera;

  // ── Panel sheet ────────────────────────────────────────────────────────────

  final _sheetController = DraggableScrollableController();
  double _lastAppliedInsetBottom = 0;

  // ── Map lifecycle ──────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _sheetController.addListener(_onSheetSizeChanged);
  }

  @override
  void dispose() {
    _sheetController.dispose();
    _pitchNotifier.dispose();
    _distNotifier.dispose();
    _pinOffset.dispose();
    _invalidDrop.dispose();
    _invalidDropTimer?.cancel();
    super.dispose();
  }

  // The sheet controller notifies during layout when the sheet rebuilds with
  // a new initial size (any panel push/pop/replace does this), and provider
  // writes are illegal mid-build — so writes triggered by size changes are
  // deferred to end-of-frame unless the scheduler is already idle.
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
        _writeOutsideBuild(
          () => ref.read(panelDetentProvider.notifier).settle(d),
        );
        _applyPanelInsets(fraction);
        break;
      }
    }
  }

  void _applyPanelInsets(double fraction) {
    final bottom = MediaQuery.of(context).size.height * fraction;
    if ((bottom - _lastAppliedInsetBottom).abs() < 1.0) return;
    _lastAppliedInsetBottom = bottom;
    _controller?.updateContentInsets(
      EdgeInsets.only(top: MediaQuery.of(context).padding.top, bottom: bottom),
    );
  }

  // The single source of a detent's sheet fraction (screen-derived, per
  // §PanelUxPolicy.fractionFor) — except PostDetailEntry's medium fraction,
  // which is per-entry AND mode-dependent: content mode keeps the dynamic
  // window (a photo's fixed contentAspect window, or a text post's measured
  // body), regular mode is the policy's flat mediumFraction like everything
  // else. Every call site that used to call `policy.fractionFor` directly
  // routes through here instead, so the sheet's snap sizes and the settle-
  // detection loop can never disagree about what medium means for a given
  // entry.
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

  // A photo keeps the existing width-derived window. A text post is sized to
  // its own measured body height (attribution row + padding included),
  // clamped between the policy's text floor and the photo window's own
  // fraction — never taller than a photo would open. Falls back to the floor
  // when the post body hasn't loaded yet (pagedPostsProvider not resolved to
  // this postId): a real height can't be measured yet, and the floor is the
  // smallest legitimate answer.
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

    final style = Theme.of(context).textTheme.bodyLarge ?? kContentTextFallbackStyle;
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
          // Below its smallest supported detent the sheet is mid-dismissal:
          // content holds that detent's layout and gets clipped instead of
          // being asked to shrink further, so fixed-height rows (comment
          // input, load-more footer) can never overflow during collapse.
          // At/above the floor this is a no-op (constraints.maxHeight >=
          // floorPx). The floor is the entry's own smallest detent, not a
          // global constant — post detail's content detent is smaller than
          // medium, and forcing it up to medium's height would clip the
          // photo's own floating chrome out of view.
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
    _renderer = MapSceneRenderer(_ControllerGeoJsonSink(controller));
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

  /// Jumps the top panel entry to its medium detent (the interactive
  /// counterpart is [_animateAndSettle]). The harness settles inside
  /// `tester.runAsync`, where Flutter frames aren't pumped, so an awaited
  /// Ticker-driven `animateTo` would never advance and would hang the run — a
  /// `jumpTo` is instant and needs no frame pump. The camera reframe is native
  /// (maplibre), so it runs regardless.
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

    if (layerId == kClustersLayer) {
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
          extentMetres: cluster.spread,
        ),
      );
      // A lone post (single-member cluster) opens straight into detail, with
      // the one-item list beneath it — back lands on the list, X collapses
      // the whole stack, one consistent model regardless of cluster size.
      if (cluster.memberIds.length == 1) {
        ref.read(panelStackProvider.notifier).push(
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
    } else if (layerId == kGhostClustersLayer) {
      final levels = ref.read(drillGhostsProvider);
      if (levels.isEmpty) return;
      final ghost =
          levels.last.clusters.where((c) => c.seed.id == id).firstOrNull;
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
          extentMetres: ghost.spread,
        ),
      );
    }
  }

  /// Captures the ghost level (docs/ux-guidelines.md §8) and pushes [entry]
  /// as one unit. Repeats [PanelStackNotifier.push]'s re-push guard up front:
  /// a subdivision cluster often carries the drilled seed's own id (the
  /// greedy pass seeds by rank), so re-tapping it would no-op the push while
  /// a bare capture still landed — a ghost level with no owning
  /// [ClusterEntry], which the count-based shrink can never reconcile.
  /// Capture stays before the push — see [DrillGhostsNotifier] for why it
  /// can't be reactive.
  void _pushDrillEntry(ClusterEntry entry) {
    final stack = ref.read(panelStackProvider);
    if (stack.isNotEmpty && stack.last == entry) return;
    ref
        .read(drillGhostsProvider.notifier)
        .pushLevel(ref.read(clustersProvider), excludingSeedId: entry.seedId);
    ref.read(panelStackProvider.notifier).push(entry);
  }

  /// Ghost-tap drill-root transfer (docs/ux-guidelines.md §4, §8 open
  /// question 3 resolved): retargets the ghost stack, then swaps the panel
  /// stack's drill root, mirroring [_pushDrillEntry]'s capture-then-mutate
  /// order as one unit. Repeats [PanelStackNotifier.replaceDrillRoot]'s
  /// decline guard up front for the same reason [_pushDrillEntry] repeats
  /// push's: if the replacement declined after the retarget already ran, the
  /// exclusion would desync from the actual root. Pans the camera to the new
  /// root exactly as a fresh drill push does — replaceDrillRoot doesn't
  /// change stack length, so the length-keyed focus listener in [build]
  /// never fires for it.
  void _transferDrillRoot(ClusterEntry entry) {
    final stack = ref.read(panelStackProvider);
    final rootIndex = stack.lastIndexWhere((e) => e is ClusterEntry);
    if (rootIndex == -1 || stack[rootIndex] == entry) return;
    ref.read(drillGhostsProvider.notifier).retarget(entry.seedId);
    ref.read(panelStackProvider.notifier).replaceDrillRoot(entry);
    ref.read(mapFocusProvider.notifier).centreOnPosition(
          entry.seedLat,
          entry.seedLng,
          extentMetres: entry.extentMetres,
        );
  }

  // A tap on bare map; the director's tap policy decides what it means.
  // Compose overrides it (→ return to pin placement); a free/anchored surface
  // at a detent where map gestures aren't live treats the tap as a yield bid
  // (docs/ux-guidelines.md §4); a drilled cluster on top drills out one level;
  // everywhere else the policy is the default no-op, so this changes nothing.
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

  // Yielding law: a bare-map tap on a surface whose gestures aren't live at
  // this detent steps the sheet down to the policy's landing detent and
  // hands the map back, instead of being ignored. Re-derives the top entry
  // and detent rather than trusting the tap policy snapshot, since the tap
  // handler can fire after a stack/detent change invalidates it.
  Future<void> _onMapTapYield() async {
    final stack = ref.read(panelStackProvider);
    if (stack.isEmpty) return;
    final top = stack.last;
    final policy = ref.read(panelUxPolicyProvider);
    final detent = ref.read(panelDetentProvider);
    final rawTarget = policy.mapTapYield(top.anchorMode, detent);
    if (rawTarget == null) return;
    // The policy's yield target is a cross-surface constant (medium) that a
    // narrow-detent entry may not support — post detail has no medium, so
    // this lands on the nearest supported detent below it instead (content).
    final target = policy.clampDetent(rawTarget, top.supportedDetents);

    await _animateAndSettle(target, top);
  }

  // Shared by every path that moves the sheet to a specific detent
  // programmatically (yield, push, paging-at-content, a detent request):
  // awaits the sheet's own animation before flipping panelDetentProvider,
  // rather than settling immediately alongside starting it. PostCard reads
  // panelDetentProvider to decide which of two structurally different
  // ListViews to render (_buildFull vs _buildContent) — settling immediately
  // swaps that structure out from under the sheet's controller mid-animation
  // and stalls DraggableScrollableController.animateTo entirely (observed:
  // zero ticks). Waiting for the animation to finish first means nothing
  // touches the content scrollable until the sheet has already stopped
  // moving.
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

  // Shared by the yield path and the focal-change listener: reapplies panel
  // insets for the given band, then re-centres on the director's current
  // focal point (if any) so the camera stays framed after the band changes.
  // An extent-bearing focal (a cluster drill) also fits the zoom to its
  // spread instead of only panning — see [_drillFitZoom].
  void _reframeToFocal(double fraction) {
    _applyPanelInsets(fraction);
    final director = ref.read(mapDirectorProvider);
    final lat = director.focalLat;
    final lng = director.focalLng;
    if (lat == null || lng == null) return;
    final extent = director.focalExtentMetres;
    if (extent == null || !_kDrillFitZoomEnabled) {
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

  // The zoom at which a circle of [extentMetres] radius around [latDeg],
  // padded by [_kDrillFitPaddingFactor], fills the smaller dimension of the
  // visible band above the panel (at [bottomFraction]) — so a drilled
  // cluster's whole spread lands on-screen instead of rendering inside its
  // parent's old, tighter footprint. Reuses [zoomForPixelRadius], the same
  // metres-to-zoom framing math already calibrated for the pin-placement
  // ring, rather than the cluster-bin model's own (differently calibrated)
  // metresPerPixel — both convert ground distance to zoom, but only this one
  // has been validated against a real on-screen framing target.
  double _drillFitZoom(double extentMetres, double latDeg, double bottomFraction) {
    final size = MediaQuery.of(context).size;
    final topInset = MediaQuery.of(context).padding.top;
    final bandHeightPx = size.height - topInset - size.height * bottomFraction;
    final availableRadiusPx = min(size.width, bandHeightPx) / 2;
    final framedMetres =
        max(extentMetres, _kDrillFitFloorMetres) * _kDrillFitPaddingFactor;
    return zoomForPixelRadius(framedMetres, availableRadiusPx, latDeg)
        .clamp(kMinZoom, kMaxZoom);
  }

  Future<void> _onStyleLoaded() async {
    final c = _controller;
    if (c == null) return;

    try {
      const empty = <String, dynamic>{
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      };

      await c.addGeoJsonSource(kFarSource, empty);
      await c.addCircleLayer(
        kFarSource,
        kFarLayer,
        const CircleLayerProperties(circleRadius: 16, circleColor: '#888888'),
      );
      // Interim readout of the raw metrics until the far-cell presentation
      // pass (patina ramp + pulse glow) replaces it.
      await c.addSymbolLayer(
        kFarSource,
        'far-label-layer',
        const SymbolLayerProperties(
          textField: [
            Expressions.concat,
            'pulse ',
            [Expressions.get, 'pulse'],
            '\npatina ',
            [Expressions.get, 'patina'],
          ],
          textSize: 10,
          textColor: '#ffffff',
          textHaloColor: '#555555',
          textHaloWidth: 1,
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        enableInteraction: false,
      );

      await c.addGeoJsonSource(kGhostClustersSource, empty);
      // Added before the live clusters layer so it paints underneath — the
      // scoped-out context a drill leaves visible. Interactive (a tap
      // transfers the drill root, docs/ux-guidelines.md §4/§8), but the live
      // kClustersLayer is added after this one and so sits on top in style
      // order: the plugin resolves a tap to a single (topmost) interactive
      // layer per point, so an overlapping tap always resolves to the live
      // layer, never both.
      await c.addCircleLayer(
        kGhostClustersSource,
        kGhostClustersLayer,
        CircleLayerProperties(
          circleRadius: clusterRadiusExpression(),
          circleColor: '#111111',
          circleOpacity: _ghostClusterOpacity,
          circlePitchAlignment: 'map',
          circlePitchScale: 'map',
        ),
      );

      if (kDebugClusterHulls) {
        await c.addGeoJsonSource(kClusterHullSource, empty);
        // Added before the live clusters layer (same insert-before-via-
        // call-order convention as kFarLayer/kGhostClustersLayer above), so
        // both hull layers paint below kClustersLayer — the true member-hull
        // footprint sits under the marker layers instead of over them.
        await c.addFillLayer(
          kClusterHullSource,
          kClusterHullLayer,
          FillLayerProperties(
            fillColor: [Expressions.get, 'color'],
            fillOpacity: 0.25,
          ),
          enableInteraction: false,
        );
        // A hard, full-strength outline over the translucent fill so cell
        // boundaries read clearly where neighbouring hulls meet.
        await c.addLineLayer(
          kClusterHullSource,
          kClusterHullOutlineLayer,
          LineLayerProperties(
            lineColor: [Expressions.get, 'color'],
            lineWidth: 2.0,
          ),
          enableInteraction: false,
        );
      }

      await c.addGeoJsonSource(kClustersSource, empty);
      // Smooth GPU circles laid flat on the map plane (pitch-alignment: map),
      // so they foreshorten with tilt instead of billboarding at the camera.
      await c.addCircleLayer(
        kClustersSource,
        kClustersLayer,
        CircleLayerProperties(
          circleRadius: clusterRadiusExpression(),
          circleColor: [
            Expressions.match,
            [Expressions.get, 'hl'],
            2,
            '#E05C5C',
            1,
            '#666666',
            '#111111',
          ],
          circlePitchAlignment: 'map',
          circlePitchScale: 'map',
        ),
      );
      await c.addSymbolLayer(
        kClustersSource,
        'clusters-count-layer',
        const SymbolLayerProperties(
          textField: [Expressions.get, 'count'],
          textSize: 12,
          textColor: '#ffffff',
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        filter: ['has', 'count'],
        enableInteraction: false,
      );
      await c.addSymbolLayer(
        kClustersSource,
        'clusters-type-layer',
        const SymbolLayerProperties(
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
          textSize: 12,
          textColor: '#ffffff',
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        filter: [
          '!',
          ['has', 'count'],
        ],
        enableInteraction: false,
      );

      await c.addGeoJsonSource(kPinRadiusSource, empty);
      await c.addCircleLayer(
        kPinRadiusSource,
        kPinRadiusLayer,
        CircleLayerProperties(
          circleRadius: pinRadiusExpression(),
          circleColor: '#4A90E2',
          circleOpacity: 0.15,
          circleStrokeWidth: 1.5,
          circleStrokeColor: '#4A90E2',
          circleStrokeOpacity: 0.6,
        ),
        enableInteraction: false,
      );

      await c.addGeoJsonSource(kPinSource, empty);
      await c.addCircleLayer(
        kPinSource,
        kPinLayer,
        const CircleLayerProperties(circleRadius: 8, circleColor: '#E05C5C'),
        enableInteraction: false,
      );

      if (mounted) {
        setState(() => _styleLoaded = true);
        final scene = ref.read(mapSceneProvider);
        _renderer?.apply(scene);
        if (kDebugClusterHulls) _updateClusterHulls(scene);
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

  // Debug hull overlay only (kDebugClusterHulls): rebuilds kClusterHullSource
  // from [scene]'s live clusters and ghost stratum, straight on the
  // controller — kept off the MapSceneRenderer/MapScene path so the whole
  // overlay can be deleted by removing this method, its call sites, and the
  // flag. Correctness over speed: rebuilds the id→row map every call.
  void _updateClusterHulls(MapScene scene) {
    final near = ref.read(mapDataProvider).near;
    final sweep = ref.read(mapDataProvider).sweepPosition;
    if (sweep == null || near.isEmpty) {
      _controller?.setGeoJsonSource(kClusterHullSource, {
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      });
      return;
    }
    final rowForId = <String, int>{
      for (var i = 0; i < near.ids.length; i++) near.ids[i]: i,
    };
    final projection = LocalProjection(sweep.latitude, sweep.longitude);
    final features = <Map<String, dynamic>>[];
    var index = 0;
    for (final c in scene.clusters) {
      final f = _clusterHullFeature(c, index, rowForId, near, projection);
      if (f != null) features.add(f);
      index++;
    }
    for (final c in scene.ghostClusters) {
      final f = _clusterHullFeature(c, index, rowForId, near, projection);
      if (f != null) features.add(f);
      index++;
    }
    _controller?.setGeoJsonSource(kClusterHullSource, {
      'type': 'FeatureCollection',
      'features': features,
    });
  }

  // ── Camera ─────────────────────────────────────────────────────────────────

  Future<void> _onCameraIdle() async {
    if (_controller == null || !_styleLoaded) return;
    final pos = _controller!.cameraPosition;
    final zoom = pos?.zoom ?? kInitialZoom;
    final latDeg = pos?.target.latitude ?? kClusterBinReferenceLatDeg;
    _pitchNotifier.value = pos?.tilt ?? 0.0;
    _distNotifier.value = cameraDistanceMetres(
      zoom: zoom,
      latDeg: latDeg,
      viewportHeightPx: MediaQuery.of(context).size.height,
    );
    // viewportRatio is always 1.0 this pass — no compact/drill-in view feeds
    // a smaller window yet; see the map context.md Todo.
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

  void _recentre() {
    final position = ref.read(locationProvider).value;
    if (position == null) return;
    _controller?.animateCamera(
      CameraUpdate.newLatLng(LatLng(position.latitude, position.longitude)),
    );
  }

  void _resetTilt() {
    final cam = _controller?.cameraPosition;
    if (cam == null) return;
    _controller?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(target: cam.target, zoom: cam.zoom, tilt: 0, bearing: 0),
      ),
    );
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
    _controller?.updateContentInsets(EdgeInsets.zero);
    ref.read(createPostProvider.notifier).beginCreate();
    // Flatten tilt so the ring stays a true radius — a pitched view foreshortens
    // ground distance, letting the pin land past the intended 50 m circle.
    final bearing = _controller?.cameraPosition?.bearing ?? 0.0;
    _controller?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: LatLng(lat, lng),
          zoom: _placementZoom,
          tilt: 0,
          bearing: bearing,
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

  // Dropped coordinate, read from the map's OWN projection at commit/save so it
  // stays correct under any camera bearing/zoom/tile convention — hand-rolled
  // pixel math can't account for rotation. The map is gesture-locked during
  // placement, so this single query is stable (not mid-animation). Result is
  // clamped to the 50 m radius in metres, which is rotation-independent.
  //
  // NOTE: if the placed point is off by exactly the device pixel ratio on a real
  // device, the plugin wants device pixels here — scale the Point by
  // MediaQuery.of(context).devicePixelRatio.
  Future<({double lat, double lng})> _pinLatLng() async {
    final controller = _controller;
    if (controller == null) return (lat: _anchorLat, lng: _anchorLng);
    final off = _pinOffset.value;
    final latLng = await controller.toLatLng(Point(off.dx, off.dy));
    return clampLatLngToRadius(
      latLng.latitude,
      latLng.longitude,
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
    final ll = await _pinLatLng();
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
    final ll = await _pinLatLng();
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
          ref.read(panelStackProvider.notifier).push(
                PostDetailEntry(
                  postId: id,
                  siblingIds: [id],
                  lat: lat,
                  lng: lng,
                  hasPhoto: cp.photo != null ||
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
  // by compose's discard (X always clears the whole stack — docs/ux-guidelines
  // §5 — so an edit-draft discard lands on browse, not back on Drafts).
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

  // Camera focal point for the entry revealed on top of the stack — shared by
  // the push and pop branches of the panel-stack listener so the mapping
  // can't drift between the two. [preservePrimaryId] carries the outgoing
  // focus's primaryId through into a revealed ClusterEntry rather than
  // clearing it — set only on a pop (the push branch below always leaves it
  // false), and only actually preserves anything when the entry popped off
  // was a PostDetailEntry, since that's the only thing that ever sets
  // primaryId. [mapFocusProvider]'s primaryId is already kept correctly
  // in sync with whichever sibling is on screen during paging (see
  // PostDetailPanel._onCardChanged) — reading it live here rather than
  // tracking a duplicate field means a pop always preserves whichever post
  // was actually last viewed, paging included.
  void _applyRevealedFocus(PanelEntry entry, {bool preservePrimaryId = false}) {
    switch (entry) {
      case ClusterEntry(:final seedLat, :final seedLng, :final extentMetres):
        final preservedId =
            preservePrimaryId ? ref.read(mapFocusProvider).primaryId : null;
        ref.read(mapFocusProvider.notifier).centreOnPosition(
              seedLat,
              seedLng,
              extentMetres: extentMetres,
              postId: preservedId,
            );
      case PostDetailEntry(:final lat, :final lng, :final postId):
        ref.read(mapFocusProvider.notifier).centreOnPosition(lat, lng, postId: postId);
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
    final styleUrl =
        'https://api.maptiler.com/maps/streets-v2/style.json?key=$apiKey';
    final panelStack = ref.watch(panelStackProvider);
    // Debug HUD readout — physical dist, cluster bin (the clustering key),
    // pitch, cluster count.
    final clusterBin = ref.watch(clusterBinProvider);
    final clusterCount = ref.watch(clustersProvider).length;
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
      if (!_styleLoaded) return;
      _renderer?.apply(scene);
      if (kDebugClusterHulls) _updateClusterHulls(scene);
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

    // Camera choreography (docs/ux-guidelines.md §7): a push applies the new
    // top's focal point; a pop re-applies the *revealed* entry's focal point
    // (drilling out must land back where that level was looking) and popping
    // to empty clears focus entirely. Only push settles the sheet to the
    // entry's own detent — a pop reveals an entry that's already showing at
    // whatever detent it was left at.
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

    // Paging within post detail (replaceTop) doesn't change stack length, so
    // the push-settle listener above never fires for it — but a sibling can
    // need a different medium fraction (photo vs text content-mode window,
    // or a longer body), so the sheet must re-animate when settled there.
    // Deferred a frame: CardStack keys PostCard by post id, so paging mounts
    // a fresh card (and a fresh content scrollable) on the very next
    // rebuild — starting the sheet's animation before that rebuild lands
    // hits the same stalled-ticker issue _animateAndSettle works around for
    // the settle path (see its doc comment), just triggered by CardStack's
    // own rebuild instead of a panelDetentProvider write.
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

    // A panel surface's bid to move the sheet to a specific detent (defect
    // 8: the content-detent action bar's comment count asking for room to
    // read) — mirrors the yield path's animate mechanism, clamped to the
    // top entry's supported detents the same way a yield target is.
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
      _controller?.updateContentInsets(
        active
            ? EdgeInsets.zero
            : EdgeInsets.only(top: MediaQuery.of(context).padding.top),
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
            scrollGesturesEnabled: !director.locked,
            zoomGesturesEnabled: !director.locked,
            rotateGesturesEnabled: !director.locked,
            tiltGesturesEnabled: !director.locked,
            doubleClickZoomEnabled: !director.locked,
            onMapCreated: _onMapCreated,
            onStyleLoadedCallback: _onStyleLoaded,
            onCameraIdle: _onCameraIdle,
            onMapClick: _onMapTap,
          ),
          // TODO: remove before release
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
                        'clusters$clusterCount',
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
          if (!director.locked) ...[
            Positioned(
              right: 16,
              bottom: 152 + MediaQuery.of(context).padding.bottom,
              child: FloatingActionButton.small(
                heroTag: 'reset-tilt',
                tooltip: 'Reset tilt',
                onPressed: _resetTilt,
                child: const Icon(Icons.threed_rotation),
              ),
            ),
            Positioned(
              right: 16,
              bottom: 100 + MediaQuery.of(context).padding.bottom,
              child: FloatingActionButton.small(
                heroTag: 'recentre',
                onPressed: _recentre,
                child: const Icon(Icons.my_location),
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
    final hasPhoto =
        photo != null || (!photoCleared && existingImage != null);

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
            existingImage, MediaVariant.postFull),
        fit: BoxFit.contain,
        width: double.infinity,
        errorBuilder: (context, error, stackTrace) =>
            const SizedBox.shrink(),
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
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc) =>
      _controller.setGeoJsonSource(sourceId, fc);
}

// ── Debug hull overlay (kDebugClusterHulls) ─────────────────────────────────

/// Builds a GeoJSON Polygon feature from [cluster]'s member hull, or null if
/// fewer than 3 members resolve to a row in [near] (via [rowForId]) or the
/// resolved points turn out collinear — a degenerate hull can't fill.
/// [colorIndex] picks this feature's colour from [_kDebugHullColors].
Map<String, dynamic>? _clusterHullFeature(
  MarkerCluster cluster,
  int colorIndex,
  Map<String, int> rowForId,
  NearPointColumns near,
  LocalProjection projection,
) {
  final points = <Point<double>>[];
  for (final id in cluster.memberIds) {
    final row = rowForId[id];
    if (row == null) continue;
    points.add(projection.project(near.lats[row], near.lngs[row]));
  }
  if (points.length < 3) return null;

  final hull = convexHull(points);
  if (hull.length < 3) return null;

  final ring = <List<double>>[];
  for (final p in hull) {
    final ll = projection.unproject(p.x, p.y);
    ring.add([ll.lng, ll.lat]);
  }
  ring.add(ring.first); // GeoJSON polygon rings must close.

  return {
    'type': 'Feature',
    'geometry': {
      'type': 'Polygon',
      'coordinates': [ring],
    },
    'properties': {
      'color': _kDebugHullColors[colorIndex % _kDebugHullColors.length],
    },
  };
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
  /// [rankSpreadClusters]) — highest-ranked first. The harness drills the
  /// first and hops the rest so one run shows shape quality degrade from clean
  /// (top rank) to gerrymandered (low rank).
  List<String> rankSpreadSeedIds() => [
        for (final c in rankSpreadClusters(_ref.read(clustersProvider)))
          c.seed.id,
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
        extentMetres: target.spread,
      ),
    );
    if (target.memberIds.length == 1) {
      _ref.read(panelStackProvider.notifier).push(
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
    final ghost =
        levels.last.clusters.where((c) => c.seed.id == seedId).firstOrNull;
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
        extentMetres: ghost.spread,
      ),
    );
    await _ref.read(clustersProvider.notifier).whenSettled();
  }

  /// Settles the open drill panel to its medium detent — the harness frames
  /// the drill scene here so more of the map (sub-clusters and ghosts) is
  /// visible above the sheet than at the default (large) opening detent.
  Future<void> settleToMedium() => _settleToMedium();
}
