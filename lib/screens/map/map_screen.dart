import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../api/posts_api.dart';
import '../../clustering/zoom_radius.dart';
import '../../map_render/map_scene_renderer.dart';
import '../../map_render/radius_expression.dart';
import '../../map_render/map_sources.dart';
import '../../models/discovery_cell.dart';
import '../../models/post.dart';
import '../../models/visibility.dart';
import '../../providers/derived/clusters_provider.dart';
import '../../providers/derived/discovery_provider.dart';
import '../../providers/sources/feed_provider.dart';
import '../../providers/sources/location_provider.dart';
import '../../providers/sources/pin_capture_provider.dart';
import '../../providers/scene/map_mode_provider.dart';
import '../../providers/scene/map_scene_provider.dart';
import '../../providers/sources/auth_provider.dart';
import '../../providers/sources/readable_points_provider.dart';
import '../../utils/geo_utils.dart';
import '../../utils/h3_utils.dart';
import '../../providers/scene/focus_channel_provider.dart';
import '../../providers/scene/panel_height_provider.dart';
import '../../providers/scene/panel_stack_provider.dart';
import '../../widgets/panel/cluster_panel.dart';
import '../../widgets/panel/create_post_panel.dart';
import '../../widgets/panel/panel_region.dart';
import '../../widgets/posts/post_panel.dart';
import '../filter/filter_sheet.dart';
import '../profile/drafts_screen.dart';
import '../profile/edit_profile_screen.dart';
import '../profile/friends_screen.dart';
import '../profile/recently_deleted_screen.dart';
import '../profile/user_search_screen.dart';
import '../profile/user_profile_screen.dart';

const _panelHeightFraction = 0.75;
// Margin between the pin-placement ring and the shorter screen edge, so the
// 50 m circle fills most of the view with a little breathing room.
const _pinRingMarginPx = 24.0;
// How long the invalid-drop "X" lingers on the map after a release outside the ring.
const _invalidDropFlash = Duration(milliseconds: 800);

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  MapLibreMapController? _controller;
  bool _styleLoaded = false;
  MapSceneRenderer? _renderer;

  final _zoomNotifier = ValueNotifier<double>(0.0);
  bool _hasCentredOnUser = false;

  // True while a create-post request (draft or publish) is in flight.
  bool _createPostSubmitting = false;
  // True while the pill's save-draft request is in flight.
  bool _pillSubmitting = false;

  // ── Pin placement (pixel space) ──────────────────────────────────────────────
  // The pin, ring and invalid-drop marker are pixel overlays during placement:
  // smooth, with no platform round-trip. lat/lng is derived from the pin's pixel
  // offset (via the frozen anchor + placement zoom) only when a post is saved or
  // created — never per drag frame.
  final _pinOffset = ValueNotifier<Offset>(Offset.zero);
  final _invalidDrop = ValueNotifier<Offset?>(null);
  Timer? _invalidDropTimer;
  double _ringRadiusPx = 0;
  double _placementZoom = kInitialZoom;
  Offset _lastValidOffset = Offset.zero;
  bool _dragging = false;
  CameraPosition? _preCaptureCamera;

  // ── Panel sheet ────────────────────────────────────────────────────────────

  final _sheetController = DraggableScrollableController();

  // Last inset bottom pushed to the map — used to avoid redundant
  // updateContentInsets calls when the detent hasn't changed.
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
    _zoomNotifier.dispose();
    _pinOffset.dispose();
    _invalidDrop.dispose();
    _invalidDropTimer?.cancel();
    super.dispose();
  }

  // Called every frame while the sheet is moving. Only updates state when the
  // sheet has settled at a recognised snap point.
  void _onSheetSizeChanged() {
    if (!_sheetController.isAttached) return;
    final size = _sheetController.size;
    const epsilon = 0.003;

    if (size < epsilon) {
      ref.read(panelStackProvider.notifier).collapse();
      return;
    }

    for (final h in PanelHeight.values) {
      if ((size - h.fraction).abs() < epsilon) {
        ref.read(panelHeightProvider.notifier).settle(h);
        _applyPanelInsets(h.fraction);
        break;
      }
    }
  }

  // Pushes content insets to the map. Skips the call when the bottom hasn't
  // meaningfully changed (< 1 logical pixel) to avoid redundant platform work.
  void _applyPanelInsets(double fraction) {
    final bottom = MediaQuery.of(context).size.height * fraction;
    if ((bottom - _lastAppliedInsetBottom).abs() < 1.0) return;
    _lastAppliedInsetBottom = bottom;
    _controller?.updateContentInsets(EdgeInsets.only(
      top: MediaQuery.of(context).padding.top,
      bottom: bottom,
    ));
  }

  // Builds the DraggableScrollableSheet that hosts PanelRegion. Snap points
  // and lock state are derived from the active entry's supportedHeights /
  // heightLocked properties so each panel controls its own behaviour.
  Widget _buildDraggablePanel(PanelEntry top) {
    final remembered = ref.read(panelHeightProvider);
    final initialHeight = top.heightLocked
        ? PanelHeight.large
        : (top.honoursRememberedHeight && top.supportedHeights.contains(remembered)
            ? remembered
            : top.initialHeight);

    // Intermediate snap points — everything in supportedHeights except the
    // largest (which is implicitly maxChildSize).
    final midSnaps = top.supportedHeights
        .where((h) => h != top.supportedHeights.last)
        .map((h) => h.fraction)
        .toList();

    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: initialHeight.fraction,
      minChildSize: top.heightLocked ? PanelHeight.large.fraction : 0.0,
      maxChildSize: PanelHeight.large.fraction,
      snap: !top.heightLocked,
      snapSizes: midSnaps,
      builder: (_, scrollController) => PanelRegion(
        scrollController: scrollController,
        builder: _panelEntry,
      ),
    );
  }

  void _onMapCreated(MapLibreMapController controller) {
    _controller = controller;
    _renderer = MapSceneRenderer(_ControllerGeoJsonSink(controller));
    controller.onFeatureTapped.add(_onFeatureTapped);
  }

  void _onFeatureTapped(
    Point<double> point,
    LatLng coords,
    String id,
    String layerId,
    dynamic annotation,
  ) {
    // Block feature taps during pin placement so cluster/discovery taps can't
    // interrupt the drag-and-place flow.
    if (ref.read(pinCaptureProvider).active) return;

    if (layerId == kDiscoveryLayer) {
      final match = ref
          .read(discoveryProvider)
          .value
          ?.where((c) => c.cellId == id)
          .firstOrNull;
      if (match != null) _showOutOfRangeSheet(match);
    }
    if (layerId == kClustersLayer) {
      final bin = ref.read(zoomBinProvider);
      final cluster = ref
          .read(clustersProvider(bin))
          .where((c) => c.seed.id == id)
          .firstOrNull;
      final pos = ref.read(locationProvider).value;
      if (cluster == null || pos == null) return;
      ref.read(panelStackProvider.notifier).push(
            ClusterEntry(
              seedId: cluster.seed.id,
              memberIds: cluster.memberIds,
              lat: pos.latitude,
              lng: pos.longitude,
            ),
          );
    }
  }

  Future<void> _onStyleLoaded() async {
    final c = _controller;
    if (c == null) return;

    try {
      const empty = <String, dynamic>{
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      };

      // Discovery source added first so it renders beneath cluster markers.
      await c.addGeoJsonSource(kDiscoverySource, empty);
      await c.addCircleLayer(
        kDiscoverySource,
        kDiscoveryLayer,
        const CircleLayerProperties(
          circleRadius: 16,
          circleColor: '#888888',
        ),
      );
      await c.addSymbolLayer(
        kDiscoverySource,
        'discovery-count-layer',
        const SymbolLayerProperties(
          textField: [Expressions.get, 'range'],
          textSize: 10,
          textColor: '#ffffff',
          textHaloColor: '#555555',
          textHaloWidth: 1,
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        enableInteraction: false,
      );

      // Cluster markers on top of discovery.
      await c.addGeoJsonSource(kClustersSource, empty);
      await c.addCircleLayer(
        kClustersSource,
        kClustersLayer,
        CircleLayerProperties(
          circleRadius: clusterRadiusExpression(),
          circleColor: [
            Expressions.match,
            [Expressions.get, 'hl'],
            2, '#E05C5C',
            1, '#666666',
            '#111111',
          ],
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
            'text_only', 'T',
            'camera', 'C',
            'album', 'A',
            '',
          ],
          textSize: 12,
          textColor: '#ffffff',
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        filter: ['!', ['has', 'count']],
        enableInteraction: false,
      );

      // Feed pins on top of clusters.
      await c.addGeoJsonSource(kFeedSource, empty);
      await c.addCircleLayer(
        kFeedSource,
        kFeedLayer,
        const CircleLayerProperties(circleRadius: 10, circleColor: '#111111'),
      );

      // Pin radius ring — translucent circle centred on anchor, sized in
      // ground metres. Added before pin marker so marker renders on top.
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

      // Pin marker — accent dot on top of the radius ring.
      await c.addGeoJsonSource(kPinSource, empty);
      await c.addCircleLayer(
        kPinSource,
        kPinLayer,
        const CircleLayerProperties(
          circleRadius: 8,
          circleColor: '#E05C5C',
        ),
        enableInteraction: false,
      );

      if (mounted) {
        setState(() => _styleLoaded = true);
        _renderer?.apply(ref.read(mapSceneProvider));
      }
    } catch (e, st) {
      debugPrint('[STYLE] ERROR: $e\n$st');
    }
  }

  // ── Camera ─────────────────────────────────────────────────────────────────

  Future<void> _onCameraIdle() async {
    if (_controller == null || !_styleLoaded) return;
    final zoom = _controller!.cameraPosition?.zoom ?? kInitialZoom;
    _zoomNotifier.value = zoom;
    ref.read(zoomBinProvider.notifier).update(zoomBin(zoom));
  }

  void _recentre() {
    final position = ref.read(locationProvider).value;
    if (position == null) return;
    _controller?.animateCamera(
      CameraUpdate.newLatLng(LatLng(position.latitude, position.longitude)),
    );
  }

  // ── Pin placement ────────────────────────────────────────────────────────────

  Offset get _screenCentre {
    final size = MediaQuery.of(context).size;
    return Offset(size.width / 2, size.height / 2);
  }

  // Enters pin mode anchored on [lat]/[lng]: freezes the anchor, frames the ring
  // to the screen, snapshots the camera, and recentres + zooms the map onto the
  // spot. Shared by tap-to-place and (future) drag-from-FAB.
  void _beginPlacement(double lat, double lng) {
    final size = MediaQuery.of(context).size;
    _ringRadiusPx = min(size.width, size.height) / 2 - _pinRingMarginPx;
    _placementZoom = zoomForPixelRadius(kMaxPinDistanceMetres, _ringRadiusPx, lat)
        .clamp(kMinZoom, kMaxZoom);
    _preCaptureCamera = _controller?.cameraPosition;
    _pinOffset.value = _screenCentre;
    _lastValidOffset = _screenCentre;
    ref.read(pinCaptureProvider.notifier).enter(anchorLat: lat, anchorLng: lng);
    _controller?.animateCamera(
      CameraUpdate.newLatLngZoom(LatLng(lat, lng), _placementZoom),
    );
  }

  // Tap the pin button: drop the pin on the user's location, placed and ready to
  // nudge. The near-instant path.
  void _onPinFabTap() {
    final position = ref.read(locationProvider).value;
    if (position == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Waiting for your location…')),
      );
      return;
    }
    _beginPlacement(position.latitude, position.longitude);
    ref.read(pinCaptureProvider.notifier).place();
  }

  // Nudge the pin by the drag delta — grab anywhere, the pin moves relative to
  // your finger (never jumps under it). Pure pixel; no map round-trip.
  void _onNudgeStart(DragStartDetails _) {
    if (!ref.read(pinCaptureProvider).active) return;
    setState(() => _dragging = true);
  }

  void _onNudgeUpdate(DragUpdateDetails d) {
    if (!ref.read(pinCaptureProvider).active) return;
    _pinOffset.value += d.delta;
  }

  // Fast pixel check (no trig) on release: inside the ring ⇒ planted; outside ⇒
  // flash an X at the attempted spot and snap back to the last valid position.
  void _onNudgeEnd(DragEndDetails _) {
    if (!ref.read(pinCaptureProvider).active) return;
    setState(() => _dragging = false);
    final delta = _pinOffset.value - _screenCentre;
    final inRange = delta.distanceSquared <= _ringRadiusPx * _ringRadiusPx;
    if (inRange) {
      _lastValidOffset = _pinOffset.value;
      ref.read(pinCaptureProvider.notifier).place();
    } else {
      _flashInvalidDrop(_pinOffset.value);
      if (ref.read(pinCaptureProvider).placed) {
        _pinOffset.value = _lastValidOffset;
      } else {
        _exitPinCapture();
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

  // The dropped coordinate, computed once (at save/create) from the frozen
  // anchor + placement zoom + the pin's pixel offset from the ring centre.
  ({double lat, double lng}) _pinLatLng() {
    final cap = ref.read(pinCaptureProvider);
    final centre = _screenCentre;
    return latLngFromScreenOffset(
      anchorLat: cap.anchorLat!,
      anchorLng: cap.anchorLng!,
      zoom: _placementZoom,
      dxPx: _pinOffset.value.dx - centre.dx,
      dyPx: _pinOffset.value.dy - centre.dy,
    );
  }

  // ── Create-post actions ────────────────────────────────────────────────────

  // Options-bar Save-draft: an empty location-only draft at the placed pin.
  Future<void> _saveDraftFromPin() async {
    if (!ref.read(pinCaptureProvider).placed) return;
    final ll = _pinLatLng();
    setState(() => _pillSubmitting = true);
    try {
      await createPost(
        body: '',
        lat: ll.lat,
        lng: ll.lng,
        visibility: Visibility.public,
        publish: false,
      );
      _exitPinCapture();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Saved to drafts')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _pillSubmitting = false);
    }
  }

  // Options-bar Create-post: lock in the dropped coordinate, then open the
  // compose panel (which reads it back from pinCapture).
  void _openComposePanel() {
    if (!ref.read(pinCaptureProvider).placed) return;
    final ll = _pinLatLng();
    ref.read(pinCaptureProvider.notifier).setLatLng(ll.lat, ll.lng);
    ref.read(panelStackProvider.notifier).push(const CreatePostEntry());
  }

  // Called from compose panel via callbacks.
  Future<void> _submitCreatePost({
    required String body,
    required Visibility visibility,
    required bool publish,
  }) async {
    final capture = ref.read(pinCaptureProvider);
    if (capture.lat == null || capture.lng == null) return;
    setState(() => _createPostSubmitting = true);
    try {
      await createPost(
        body: body,
        lat: capture.lat!,
        lng: capture.lng!,
        visibility: visibility,
        publish: publish,
      );
      // Publish stays on the post location; draft returns to browse.
      _exitPinCapture(restoreCamera: !publish);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to post: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _createPostSubmitting = false);
    }
  }

  // Tears down pin capture and pops the panel (no-op if empty). [restoreCamera]
  // returns the camera to where it was before placement — wanted when leaving
  // *without* publishing (cancel / discard / save-draft). On publish we leave it
  // on the post location (the proper post-create landing is a later task), so
  // callers pass restoreCamera: false there.
  void _exitPinCapture({bool restoreCamera = true}) {
    ref.read(pinCaptureProvider.notifier).exit();
    ref.read(panelStackProvider.notifier).pop();
    setState(() => _dragging = false);
    _invalidDrop.value = null;
    final cam = _preCaptureCamera;
    _preCaptureCamera = null;
    if (restoreCamera && cam != null) {
      _controller?.animateCamera(
        CameraUpdate.newLatLngZoom(cam.target, cam.zoom),
      );
    }
  }

  void _openProfile() {
    ref.read(panelStackProvider.notifier).push(const ProfileEntry());
  }

  void _closePanel() {
    ref.read(mapModeProvider.notifier).toBrowse();
    _controller?.updateContentInsets(EdgeInsets.zero);
  }

  void _onCentreOnPost(Post post) {
    _controller?.animateCamera(CameraUpdate.newLatLng(LatLng(post.lat, post.lng)));
    ref.read(mapModeProvider.notifier).setActivePost(post.id);
  }

  void _onCentreOnCell() {
    final mode = ref.read(mapModeProvider);
    if (mode is! CellPanelMode) return;
    _controller?.animateCamera(CameraUpdate.newLatLng(cellCenter(mode.feedKey.cell)));
    ref.read(mapModeProvider.notifier).setActivePost(null);
  }

  // ── Sheets ─────────────────────────────────────────────────────────────────

  void _showOutOfRangeSheet(DiscoveryCell cluster) {
    showModalBottomSheet(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${discoveryCountRange(cluster.postCount)} posts here',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text('Get within ${kReadableRadiusMetres.toStringAsFixed(0)}m to read them.'),
          ],
        ),
      ),
    );
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final styleUrl = 'https://api.maptiler.com/maps/streets-v2/style.json?key=$apiKey';
    final mode = ref.watch(mapModeProvider);
    final panelStack = ref.watch(panelStackProvider);
    final currentZoomBin = ref.watch(zoomBinProvider);
    final pinActive = ref.watch(pinCaptureProvider.select((p) => p.active));
    final pinPlaced = ref.watch(pinCaptureProvider.select((p) => p.placed));

    // A panel is open if the legacy MapMode switch shows one, the provider-
    // driven panel stack has an entry, or pin placement is active.
    // All three lock map gestures and hide the default FABs.
    final panelOpen = mode is! BrowseMode || panelStack.isNotEmpty || pinActive;

    // One-shot first-fix camera centring.
    ref.listen(locationProvider, (_, next) {
      next.whenData((pos) {
        if (!_hasCentredOnUser && _controller != null) {
          _hasCentredOnUser = true;
          _controller!.animateCamera(
            CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 14),
          );
        }
      });
    });

    // Single scene listener — the only thing that drives map marker updates.
    ref.listen(mapSceneProvider, (_, scene) {
      if (_styleLoaded) _renderer?.apply(scene);
    });

    // Focus channel: animate camera when a panel entry centres on a post.
    ref.listen(focusChannelProvider, (_, focus) {
      if (focus.lat != null && focus.lng != null) {
        _controller?.animateCamera(
          CameraUpdate.newLatLng(LatLng(focus.lat!, focus.lng!)),
        );
      }
    });

    // Memory: when a new entry is pushed, open at the remembered height if
    // supported; otherwise fall back to the entry's largest supported height.
    ref.listen(panelStackProvider.select((s) => s.length), (prev, curr) {
      if (curr <= (prev ?? 0)) return;
      final stack = ref.read(panelStackProvider);
      if (stack.isEmpty) return;
      final top = stack.last;
      if (top.heightLocked) return;
      final remembered = ref.read(panelHeightProvider);
      final target = top.honoursRememberedHeight && top.supportedHeights.contains(remembered)
          ? remembered
          : top.initialHeight;
      if (_sheetController.isAttached) {
        _sheetController.animateTo(
          target.fraction,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
      ref.read(panelHeightProvider.notifier).settle(target);
    });

    // Zero panel insets when the stack empties (sheet dismissed or collapsed).
    ref.listen(panelStackProvider.select((s) => s.isEmpty), (_, isEmpty) {
      if (!isEmpty) return;
      _lastAppliedInsetBottom = 0;
      _controller?.updateContentInsets(
        EdgeInsets.only(top: MediaQuery.of(context).padding.top),
      );
    });

    final stackHeight = MediaQuery.of(context).size.height * _panelHeightFraction;

    return Scaffold(
      key: const Key('map-screen'),
      body: Stack(
        children: [
          MapLibreMap(
            styleString: styleUrl,
            minMaxZoomPreference:
                const MinMaxZoomPreference(kMinZoom, kMaxZoom),
            initialCameraPosition: const CameraPosition(
              target: LatLng(51.5074, -0.1278),
              zoom: kInitialZoom,
            ),
            myLocationEnabled: true,
            myLocationTrackingMode: MyLocationTrackingMode.none,
            trackCameraPosition: true,
            scrollGesturesEnabled: !panelOpen,
            zoomGesturesEnabled: !panelOpen,
            rotateGesturesEnabled: !panelOpen,
            tiltGesturesEnabled: !panelOpen,
            doubleClickZoomEnabled: !panelOpen,
            onMapCreated: _onMapCreated,
            onStyleLoadedCallback: _onStyleLoaded,
            onCameraIdle: _onCameraIdle,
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
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: ValueListenableBuilder<double>(
                      valueListenable: _zoomNotifier,
                      builder: (_, zoom, _) => Text(
                        'z${zoom.toStringAsFixed(1)}  bin$currentZoomBin',
                        style: const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!panelOpen) ...[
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
                    onPressed: _onPinFabTap,
                    child: const Icon(Icons.push_pin),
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
          if (mode is CellPanelMode)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: stackHeight,
              child: _buildCellPanel(mode.feedKey, mode.openInCardMode),
            ),
          // ── Pin placement overlays (pixel space) ──────────────────────────
          // Hidden once the compose panel is up (panelStack not empty) — the
          // panel covers the map.
          if (pinActive && panelStack.isEmpty) ...[
            // 50 m placement ring — screen-centred, fixed pixel radius.
            IgnorePointer(
              child: Center(
                child: Container(
                  width: _ringRadiusPx * 2,
                  height: _ringRadiusPx * 2,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0x224A90E2),
                    border:
                        Border.all(color: const Color(0x994A90E2), width: 1.5),
                  ),
                ),
              ),
            ),
            // Nudge catcher — translucent, captures drags to move the pin.
            Positioned.fill(
              child: GestureDetector(
                key: const Key('pin-overlay'),
                behavior: HitTestBehavior.translucent,
                onPanStart: _onNudgeStart,
                onPanUpdate: _onNudgeUpdate,
                onPanEnd: _onNudgeEnd,
              ),
            ),
            // The pin — tip planted at _pinOffset; reddens while lifted (dragging).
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
            // Invalid-drop X — brief marker where an out-of-range release landed.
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
                            child: Icon(Icons.close,
                                size: 32, color: Color(0xFFC0392B)),
                          ),
                        ),
                ),
              ),
            ),
            // Contextual options — only once a pin is down and not mid-drag.
            if (pinPlaced && !_dragging)
              Positioned(
                left: 0,
                right: 0,
                bottom: 24 + MediaQuery.of(context).padding.bottom,
                child: Center(child: _buildOptionsBar()),
              ),
          ],
          // Provider-driven panel surface — DraggableScrollableSheet so each
          // panel controls its own snap heights and swipe-to-dismiss steps
          // through them before exiting. Self-hides when the stack is empty.
          if (panelStack.isNotEmpty)
            Positioned.fill(
              child: _buildDraggablePanel(panelStack.last),
            ),
        ],
      ),
    );
  }

  // Contextual options once a pin is down — icons so the row never overflows.
  Widget _buildOptionsBar() {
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
              onPressed: _exitPinCapture,
            ),
            const IconButton(
              tooltip: 'Add photo',
              icon: Icon(Icons.add_a_photo_outlined),
              onPressed: null, // blocked on image storage
            ),
            IconButton(
              key: const Key('pin-save-draft'),
              tooltip: 'Save draft',
              icon: const Icon(Icons.bookmark_add_outlined),
              onPressed: _pillSubmitting ? null : _saveDraftFromPin,
            ),
            const SizedBox(width: 4),
            FilledButton(
              key: const Key('pin-create-post'),
              onPressed: _openComposePanel,
              child: const Icon(Icons.edit_note),
            ),
          ],
        ),
      ),
    );
  }

  Widget _panelEntry(BuildContext context, PanelEntry entry, ScrollController? scrollController) {
    final myId = ref.read(authProvider)?.userId ?? '';
    return switch (entry) {
      FriendsEntry() => FriendsScreen(scrollController: scrollController),
      UserSearchEntry() => UserSearchScreen(scrollController: scrollController),
      DraftsEntry() => DraftsScreen(scrollController: scrollController),
      RecentlyDeletedEntry() => RecentlyDeletedScreen(scrollController: scrollController),
      EditProfileEntry() => EditProfileScreen(scrollController: scrollController),
      ProfileEntry() => UserProfileScreen(userId: myId, scrollController: scrollController),
      UserProfileEntry(:final userId) => UserProfileScreen(userId: userId, scrollController: scrollController),
      ClusterEntry(:final memberIds, :final lat, :final lng) =>
        ClusterPanel(memberIds: memberIds, lat: lat, lng: lng),
      CreatePostEntry() => CreatePostPanel(
          onSaveDraft: (body, vis) =>
              _submitCreatePost(body: body, visibility: vis, publish: false),
          onPublish: (body, vis) =>
              _submitCreatePost(body: body, visibility: vis, publish: true),
          onDiscard: _exitPinCapture,
          isSubmitting: _createPostSubmitting,
          scrollController: scrollController,
        ),
    };
  }

  Widget _buildCellPanel(FeedKey feedKey, bool openInCardMode) {
    final feedState = ref.watch(feedProvider(feedKey));

    if (feedState.posts.isEmpty) {
      if (feedState.error != null) {
        return const ColoredBox(
          color: Colors.white,
          child: Center(child: Text('Could not load posts')),
        );
      }
      if (feedState.isInitialLoading) {
        return const ColoredBox(
          color: Colors.white,
          child: Center(child: CircularProgressIndicator()),
        );
      }
    }

    return PostPanel(
      posts: feedState.posts,
      startInCardView: openInCardMode,
      onDismiss: _closePanel,
      onReturnToDefault: _onCentreOnCell,
      onCentreOnPost: _onCentreOnPost,
      onPostDeleted: (postId) {
        ref.read(feedProvider(feedKey).notifier).removePost(postId);
      },
      onPostEdited: (post) {
        ref.read(feedProvider(feedKey).notifier).updatePost(post);
      },
      onAuthorTap: (userId) =>
          ref.read(panelStackProvider.notifier).push(UserProfileEntry(userId)),
    );
  }
}

// ── Production GeoJsonSink adapter ────────────────────────────────────────────
// The untested ~3-line surface between the renderer and MapLibre.

class _ControllerGeoJsonSink implements GeoJsonSink {
  _ControllerGeoJsonSink(this._controller);
  final MapLibreMapController _controller;

  @override
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc) =>
      _controller.setGeoJsonSource(sourceId, fc);
}
