/// The map screen itself: the composition of the engine host, the marker
/// overlay, the create-post surface, the panel sheet and the controls over
/// them, plus the objects those pieces share (the engine handle, the camera
/// driver, the tap dispatcher, the location writes).
library;

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:map_patina/map_patina.dart';

import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import '../../cluster_bin_provider.dart';
import '../../clusters_provider.dart';
import '../../drill_focal_provider.dart';
import '../../map_camera_driver.dart';
import '../../map_debug.dart';
import '../../map_debug_readout.dart';
import '../../map_director_provider.dart';
import '../../map_location_coordinator.dart';
import '../../map_scene_provider.dart';
import '../../map_tap_dispatcher.dart';
import '../camera_controls_column.dart';
import '../filter_sheet.dart';
import './compose_panel.dart';
import './hulls_binding.dart';
import './map_engine_host.dart';
import './panel_sheet_host.dart';
import './pin_placement_surface.dart';
import './marker_overlay.dart';
import './marker_overlay_model.dart';
import './test_hooks.dart';

/// The attribution button's distance from the trailing map edge, logical px.
/// Bottom uses the FAB row's own margin instead (see its Positioned) so the
/// two sit on one line.
const _kAttributionRightMargin = 16.0;

/// The debug FABs' "on" background colour (capture frozen, markers hidden).
const kCaptureQuadColor = Color(0xFF00E5FF);

/// Every non-hold camera write this screen makes eases over this duration.
/// Tunable. Handed to each mover so placement, drill, location and browse
/// moves all read alike.
const _kCameraEaseDuration = Duration(milliseconds: 300);

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({
    super.key,
    this.cacheDirResolver,
    this.onTestHooksReady,
    this.liveCameraMinPublishInterval = kLiveCameraMinPublishInterval,
  });

  /// Test seam: overrides how the engine's tile cache directory is
  /// resolved, so a widget test never touches path_provider's platform
  /// channel. Null (production default) resolves it under the platform cache
  /// dir (see [MapEngineHost]).
  @visibleForTesting
  final CacheDirResolver? cacheDirResolver;

  /// Test seam: called once, the first time [MapPatinaState] mounts, with a
  /// [MapScreenTestHooks] bound to this screen's state -- lets an
  /// integration test drive the camera and drill actions without native
  /// hit-testing. Null (production default) never fires.
  @visibleForTesting
  final void Function(MapScreenTestHooks hooks)? onTestHooksReady;

  /// Test seam: forwarded to [MapCameraDriver]'s own tunable of the same
  /// name -- a widget test pumping synchronously needs it at zero.
  @visibleForTesting
  final Duration liveCameraMinPublishInterval;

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

  /// The engine as every collaborator below sees it — [MapEngineHost] mounts
  /// the engine under this handle's key, and nothing outside that file ever
  /// holds the key itself.
  final _engine = MapEngineHandle();

  /// The marker overlay's content-cadence model — minted by [MapEngineHost]
  /// where it applies scene changes, never per frame, and read by both the
  /// overlay and the engine's own marker points. Starts empty so the first
  /// frame (before any scene has arrived) paints no dots.
  final _markerModel = ValueNotifier<MarkerOverlayModel>(
    markerOverlayModelFor(MapScene.empty),
  );

  /// Location writes: the engine fix feed, centre-on-user, recentre, and the
  /// fresh fix pin placement opens against.
  late final _location = MapLocationCoordinator(
    _engine,
    ref,
    _kCameraEaseDuration,
  );

  /// Tap resolution and dispatch for both gesture entries (see
  /// [_onLockedMapTapUp] and the engine host's own `onTap`).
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

  /// Everything the camera does: pose/settle handling, the control writes,
  /// the panel insets and the reframes (drill choreography included).
  late final _driver = MapCameraDriver(
    _engine,
    ref,
    context,
    _location,
    _placement,
    _kCameraEaseDuration,
    liveCameraMinPublishInterval: widget.liveCameraMinPublishInterval,
  );

  /// Debug capture freeze — held by the screen because its FAB lives here;
  /// what it actually gates is [MapEngineHost]'s scene application.
  bool _captureFrozen = false;

  /// Whether the whole marker stack is hidden — for reading the map's own
  /// content without cards standing on it.
  bool _markersHidden = false;

  /// Side-effect subscriptions this screen owns. `listenManual` has no
  /// lifecycle of its own, so every one is closed by hand in [dispose].
  final _subscriptions = <ProviderSubscription<Object?>>[];

  /// Side-effect listeners register here, once per element lifetime, rather
  /// than from [build]. A build-time `ref.listen` is torn down and re-created
  /// on every rebuild: it force-flushes the listened provider mid-build, and
  /// each re-registration moves the listener to the end of that provider's
  /// notification order — so the order these reactions run in would drift
  /// frame to frame. Registering at mount fixes both.
  ///
  /// The order below is load-bearing: location, then the camera driver's own
  /// chain (the drill's listeners, then panel geometry), and after them — as
  /// the [build] Stack mounts them — the placement surface's director
  /// listener ahead of the sheet host's.
  @override
  void initState() {
    super.initState();
    _driver.start();
    final locationSubscription = ref.listenManual(locationProvider, (_, next) {
      next.whenData(_location.onFix);
    });
    _subscriptions.add(locationSubscription);
    _driver.registerListeners();
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    _driver.dispose();
    _placement.dispose();
    _markerModel.dispose();
    _engine.dispose();
    super.dispose();
  }

  /// The engine state now exists (see [MapEngineHost]): the camera subscribes
  /// to its pose streams, one rebuild mounts what needs a live engine (the
  /// location puck, and the overlay's swap onto the engine's own
  /// projections), and the test seam is handed out.
  void _onEngineAttached() {
    _driver.attachEngineListeners();
    setState(() {});
    widget.onTestHooksReady?.call(
      MapScreenTestHooks(
        ref,
        _engine,
        _tapDispatcher.pushDrillEntry,
        _tapDispatcher.transferDrillRoot,
        _sheetHost.settleTopToMedium,
      ),
    );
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

  /// What the marker overlay reprojects its fading markers through (see
  /// [MarkerOverlay.liveCamera]): the pose the engine holds right now, paired
  /// with the insets last written to it, so the overlay's own projection is
  /// solved against the same framing the engine is rendering.
  LiveCamera? _liveCamera() {
    final pose = _engine.pose;
    if (pose == null) return null;
    return (pose: pose, insets: _driver.appliedContentInsets);
  }

  /// Freezes or releases the debug capture (see [_captureFrozen]).
  void _toggleCapture() => setState(() => _captureFrozen = !_captureFrozen);

  /// Shows or hides the whole marker stack (see [_markersHidden]).
  void _toggleMarkers() => setState(() => _markersHidden = !_markersHidden);

  Future<void> _openProfile() async {
    final ok = await requireAuth(ref, reason: 'view your profile');
    if (ok && mounted) {
      ref.read(panelStackProvider.notifier).push(const ProfileEntry());
    }
  }

  @override
  Widget build(BuildContext context) {
    // Debug HUD readout — physical dist, cluster bin (the clustering key),
    // pitch, cluster count.
    final clusterBin = ref.watch(clusterBinProvider);
    final clusterCount = ref.watch(clustersProvider).length;
    final quadSplit = ref.watch(cameraQuadSplitProvider);
    final director = ref.watch(mapDirectorProvider);
    final debouncedFocalClusterId = ref.watch(focalClusterIdProvider);

    return Scaffold(
      key: const Key('map-screen'),
      // The keyboard moves neither the map nor the panel over it; inputs
      // that must clear it pad against the inset themselves.
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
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
              child: MapEngineHost(
                engine: _engine,
                hulls: _hullsBinding,
                markerModel: _markerModel,
                apiKey: dotenv.env['MAPTILER_API_KEY']!,
                onTap: _tapDispatcher.onTap,
                onEngineAttached: _onEngineAttached,
                cacheDirResolver: widget.cacheDirResolver,
                captureFrozen: _captureFrozen,
              ),
            ),
          ),
          // IgnorePointer keeps tap authority with MapPatina.onTap above; the
          // dots/cards/connectors track the engine's projections directly, no
          // rebuild on this screen per frame. Unmounted while
          // [_markersHidden] — the debug toggle's whole effect.
          if (!_markersHidden)
            IgnorePointer(
              // One Opacity over the whole overlay rather than a factor
              // threaded into every painter: dots, cards and connectors all
              // have to fade together, and they are already one subtree.
              child: Opacity(
                opacity: director.contentOpacity,
                child: ValueListenableBuilder<MarkerOverlayModel>(
                  valueListenable: _markerModel,
                  builder: (_, model, _) => MarkerOverlay(
                    model: model,
                    projections: _engine.projections,
                    focalMarkerId: debouncedFocalClusterId,
                    bypassPriorityFade: director.drillScope != null,
                    liveCamera: _liveCamera,
                    cardRegistry: _markerCards,
                  ),
                ),
              ),
            ),
          // The compose surface's own marker, standing in for the pin during
          // fresh compose and edit-draft alike — a sibling of the overlay
          // above, deliberately outside its content-opacity fade: it isn't
          // faded and isn't a real marker.
          ValueListenableBuilder<ComposeFraming>(
            valueListenable: _driver.composeFraming,
            builder: (_, framing, _) => ComposeMarkerPreviewHost(
              insets: framing.insets,
              settled: framing.settled,
              body: _placement.composeBody,
            ),
          ),
          // The placeholder puck: topmost map content, above the marker
          // overlay and the compose preview alike, and — unlike either —
          // outside the content-opacity fade above: it stays visible across
          // browse, placement and compose.
          ...locationPuckLayers(_engine),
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
                          _driver.tiltDegrees,
                          _driver.distanceMetres,
                        ]),
                        builder: (_, _) => Text(
                          'dist ${_driver.distanceMetres.value.toStringAsFixed(0)} m  '
                          'bin $clusterBin  '
                          'pitch${_driver.tiltDegrees.value.toStringAsFixed(0)}°  '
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
              bearingDegrees: _driver.bearingDegrees,
              zoom: _driver.zoom,
              tiltDegrees: _driver.tiltDegrees,
              onCompassTap: _driver.resetCompass,
              onCompassDrag: _driver.onCompassDrag,
              compassHoldStart: _driver.bearingHoldStart,
              onZoomTap: _driver.resetZoom,
              onZoomDrag: _driver.onZoomDrag,
              zoomHoldStart: _driver.zoomHoldStart,
              onPitchTap: _driver.cyclePitch,
              onPitchDrag: _driver.onPitchDrag,
              pitchHoldStart: _driver.pitchHoldStart,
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
              onZeroPanelInsets: _driver.zeroInsetsForPlacement,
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
}
