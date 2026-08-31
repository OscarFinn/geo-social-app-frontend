/// The create-post surface's pixel-space half: the placement ring, the pin
/// and its nudge gestures, the options bar, and the create/save/publish
/// actions the compose panel fires back into it.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:map_patina/map_patina.dart';

import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/utils/geo_utils.dart';
import '../../../posts/create_post_provider.dart';
import '../../map_director_provider.dart';
import '../../map_fetch_provider.dart';
import '../../map_location_coordinator.dart';
import '../../map_tap_dispatcher.dart';
import './map_engine_host.dart';

/// Margin between the pin-placement ring and the shorter screen edge, so the
/// 50 m circle fills most of the view with a little breathing room.
const _pinRingMarginPx = 24.0;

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
/// that keeps [_PinPlacementSurfaceState._flyToPlacementFraming] from waiting
/// on a settle the engine has no reason to emit. Sized to be tighter than any
/// difference a user could see and looser than float noise: 1e-7 degrees is
/// roughly a centimetre of ground.
const _kPlacementLatLngEpsilon = 1e-7;
const _kPlacementZoomEpsilon = 1e-3;
const _kPlacementPitchEpsilonDegrees = 1e-3;

/// The surface's seam onto the rest of the map screen. The create FAB starts
/// a placement, the panel host renders the compose form and can dismiss the
/// surface from a drag, and the camera's settle handler un-gates the
/// overlays — all of them reach [PinPlacementSurface] through this rather
/// than holding its state.
///
/// The notifiers are live from construction; the actions no-op until the
/// surface mounts and binds itself.
class PinPlacementController {
  /// True while the create FAB's one-shot location fix is in flight.
  final fabLoading = ValueNotifier<bool>(false);

  /// Live caption text, fed by the compose form's `onBodyChanged` and read by
  /// the marker preview — typing never writes to `composeProvider` (see that
  /// provider's own doc on `body`).
  final composeBody = ValueNotifier<String>('');

  _PinPlacementSurfaceState? _surface;

  /// The camera has arrived at the placement framing: un-gates the overlays.
  /// A no-op once they are already showing.
  void markPlacementSettled() => _surface?._markPlacementSettled();

  /// Create-FAB tap: opens placement against a fresh one-shot fix.
  void tapCreateFab() => _surface?.onPinFabTap();

  /// Ends the surface outright — compose state cleared, panel stack
  /// collapsed, placement reset.
  void cancelCreate() => _surface?.cancelCreate();

  /// The compose form's save-draft action.
  Future<void> saveDraftFromCompose(String body, Visibility visibility) async {
    await _surface?.saveDraftFromCompose(body, visibility);
  }

  /// The compose form's publish action.
  Future<void> publishFromCompose(String body, Visibility visibility) async {
    await _surface?.publishFromCompose(body, visibility);
  }

  /// Adjust-pin: pops the compose panel without cancelling the surface.
  void adjustPin() => _surface?.adjustPin();

  void dispose() {
    fabLoading.dispose();
    composeBody.dispose();
  }
}

/// Pin placement in pixel space: the pin, ring and invalid-drop marker are
/// screen overlays for the whole gesture, and lat/lng is derived only at
/// commit/save — never per drag frame.
class PinPlacementSurface extends ConsumerStatefulWidget {
  const PinPlacementSurface({
    super.key,
    required this.controller,
    required this.engine,
    required this.location,
    required this.tapDispatcher,
    required this.cameraEase,
    required this.onZeroPanelInsets,
  });

  final PinPlacementController controller;
  final MapEngineHandle engine;

  /// The fresh fix a placement opens against.
  final MapLocationCoordinator location;

  /// Publishing a post lands on it: the same drill entry a tap on its marker
  /// would push.
  final MapTapDispatcher tapDispatcher;

  /// The ease every camera write here takes — the map screen's own tunable,
  /// so placement's moves and its browse moves read alike.
  final Duration cameraEase;

  /// Drops the map's content insets to zero, the map screen's own inset
  /// bookkeeping included. Placement needs the camera centre to equal the
  /// geometric screen centre the overlay is drawn against.
  final VoidCallback onZeroPanelInsets;

  @override
  ConsumerState<PinPlacementSurface> createState() =>
      _PinPlacementSurfaceState();
}

class _PinPlacementSurfaceState extends ConsumerState<PinPlacementSurface> {
  // The pin, ring and invalid-drop marker are pixel overlays during
  // placement.
  final _pinOffset = ValueNotifier<Offset>(Offset.zero);
  final _invalidDrop = ValueNotifier<Offset?>(null);
  Timer? _invalidDropTimer;
  double _ringRadiusPx = 0;
  double _placementZoom = kInitialZoom;
  Offset _lastValidOffset = Offset.zero;
  bool _dragging = false;
  bool _placed = false;
  // Anchor frozen at FAB-tap time; only _pinLatLng reads it.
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

  /// Registered here, not from [build], and ahead of the sheet host's own
  /// director listener — the placement camera has to answer a director
  /// change before the sheet reframes against it.
  late final ProviderSubscription<MapDirector> _directorSubscription;

  @override
  void initState() {
    super.initState();
    widget.controller._surface = this;
    _directorSubscription = ref.listenManual(
      mapDirectorProvider,
      _onDirectorChanged,
    );
  }

  @override
  void dispose() {
    _directorSubscription.close();
    if (identical(widget.controller._surface, this)) {
      widget.controller._surface = null;
    }
    _invalidDropTimer?.cancel();
    _pinOffset.dispose();
    _invalidDrop.dispose();
    super.dispose();
  }

  /// Guarded so an ordinary browse settle never rebuilds this surface for
  /// nothing.
  void _markPlacementSettled() {
    if (_placementSettled) return;
    setState(() => _placementSettled = true);
  }

  Offset get _screenCentre {
    final size = MediaQuery.of(context).size;
    return Offset(size.width / 2, size.height / 2);
  }

  /// Opens the placement surface at ([lat], [lng]) and flies the camera to the
  /// framing the pixel overlay is drawn against. Caller must have checked a
  /// live pose exists (see [onPinFabTap]) — without one there is nothing to
  /// snapshot for the return trip and no camera to place against.
  void _beginPlacement(double lat, double lng, MapPose pose) {
    final size = MediaQuery.of(context).size;
    _ringRadiusPx = min(size.width, size.height) / 2 - _pinRingMarginPx;
    _placementZoom = zoomForPixelRadius(
      kMaxPinDistanceMetres,
      _ringRadiusPx,
      lat,
    ).clamp(kMinZoom, kMaxZoom);
    _preCaptureCamera = pose;
    _anchorLat = lat;
    _anchorLng = lng;
    _pinOffset.value = _screenCentre;
    _lastValidOffset = _screenCentre;
    widget.onZeroPanelInsets();
    ref.read(composeProvider.notifier).beginCreate();
    // Bearing is the user's to keep — only zoom and pitch are the surface's
    // to set. Captured once here so the camera write and _pinLatLng() cannot
    // diverge on it.
    _placementBearing = pose.bearing;
    _flyToPlacementFraming();
  }

  /// Writes the placement pose and arms the settle gate. Pitch flattens: a
  /// pitched view foreshortens ground distance, which both shrinks the
  /// working circle and would let the pin land past the intended 50 m.
  ///
  /// Shared by [_beginPlacement] and the adjust-pin return, so the framing
  /// the overlay is drawn against is written in exactly one place.
  void _flyToPlacementFraming() {
    final atFraming = _isAtPlacementFraming(widget.engine.pose);
    setState(() => _placementSettled = atFraming);
    // Already there: the engine would emit no settle to un-gate the overlays,
    // so skip the write entirely rather than wait for an event that can't come.
    if (atFraming) return;
    widget.engine.setCamera(
      lng: _anchorLng,
      lat: _anchorLat,
      zoom: _placementZoom,
      bearing: _placementBearing,
      pitch: 0,
      ease: widget.cameraEase,
    );
  }

  /// Whether [pose] already is the placement framing, to within the tolerances
  /// a camera write would land inside anyway. Bearing is excluded: placement
  /// adopts whatever bearing the pose carries, so it always matches.
  bool _isAtPlacementFraming(MapPose? pose) {
    if (pose == null) return false;
    return (pose.lat - _anchorLat).abs() < _kPlacementLatLngEpsilon &&
        (pose.lng - _anchorLng).abs() < _kPlacementLatLngEpsilon &&
        (pose.zoom - _placementZoom).abs() < _kPlacementZoomEpsilon &&
        pose.pitch.abs() < _kPlacementPitchEpsilonDegrees;
  }

  // FAB tap: place against a fresh one-shot high-accuracy position (see
  // MapLocationCoordinator.currentFixOrLast).
  Future<void> onPinFabTap() async {
    if (widget.controller.fabLoading.value) return;
    widget.controller.fabLoading.value = true;
    try {
      final pos = await widget.location.currentFixOrLast();
      if (pos == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Waiting for your location…')),
          );
        }
        return;
      }
      // No live pose means the camera write would be dropped silently while
      // the overlay went on drawing against a framing the map never took —
      // a pin committed for a view the user never saw. Refuse instead.
      final pose = widget.engine.pose;
      if (pose == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Map is still starting up…')),
          );
        }
        return;
      }
      _beginPlacement(pos.latitude, pos.longitude, pose);
      setState(() => _placed = true);
    } finally {
      if (mounted) widget.controller.fabLoading.value = false;
    }
  }

  void _onNudgeStart(DragStartDetails _) {
    if (!ref.read(composeProvider).active) return;
    setState(() => _dragging = true);
  }

  /// Moves the pin by the drag delta, clamped to the placement circle.
  ///
  /// Clamping the *stored* offset discards the overshoot each update, so a
  /// drag back inward moves the pin at once instead of retracing, and a drag
  /// along the wall re-projects each frame, sliding the pin around the edge.
  void _onNudgeUpdate(DragUpdateDetails d) {
    if (!ref.read(composeProvider).active) return;
    _pinOffset.value = clampToCircle(
      _pinOffset.value + d.delta,
      _screenCentre,
      _ringRadiusPx,
    );
  }

  void _onNudgeEnd(DragEndDetails _) {
    if (!ref.read(composeProvider).active) return;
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
        cancelCreate();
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

  // ── Create-post actions ────────────────────────────────────────────────

  // Options-bar Save-draft: location-only draft at the placed pin.
  Future<void> _onSaveDraftFromPin() async {
    if (!_placed) return;
    final ok = await requireAuth(ref, reason: 'save drafts');
    if (!ok) return;
    final ll = _pinLatLng();
    ref.read(composeProvider.notifier).commitPin(ll.lat, ll.lng);
    try {
      await ref.read(composeProvider.notifier).saveDraft();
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
    ref.read(composeProvider.notifier).commitPin(ll.lat, ll.lng);
    ref.read(panelStackProvider.notifier).push(const CreatePostEntry());
  }

  // Form's onSaveDraft callback — flushes body/vis then delegates to provider.
  Future<void> saveDraftFromCompose(String body, Visibility visibility) async {
    final ok = await requireAuth(ref, reason: 'save drafts');
    if (!ok) return;
    final n = ref.read(composeProvider.notifier);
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
  Future<void> publishFromCompose(String body, Visibility visibility) async {
    final ok = await requireAuth(ref, reason: 'publish posts');
    if (!ok) return;
    final n = ref.read(composeProvider.notifier);
    n.setBody(body);
    n.setVisibility(visibility);
    // Drop the camera snapshot before awaiting so the director doesn't restore
    // it on success — the user lands on the post location, not the browse camera.
    final cp = ref.read(composeProvider);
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
        // A fresh compose's photo is on `cp.photo`; an edited draft's is on
        // the original post (removable during edit, never swapped — see
        // ComposeState.photoCleared). ComposeState.postType only
        // covers the fresh case, so the marker and the panel both derive
        // from this.
        final hasPhoto =
            cp.photo != null ||
            (cp.originalDraft?.image != null && !cp.photoCleared);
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
                postType: hasPhoto ? PostType.camera : PostType.textOnly,
              ),
            );
        final pos = ref.read(locationProvider).value;
        if (pos != null) {
          widget.tapDispatcher.pushDrillEntry(
            ClusterEntry(
              leaderId: id,
              memberIds: [id],
              lat: pos.latitude,
              lng: pos.longitude,
              leaderLat: lat,
              leaderLng: lng,
            ),
          );
          // The publish landing is a lone post too — same detail-over-list
          // model as the feature-tap branch above.
          ref
              .read(panelStackProvider.notifier)
              .push(
                PostDetailEntry(
                  postId: id,
                  siblingIds: [id],
                  lat: lat,
                  lng: lng,
                  hasPhoto: hasPhoto,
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
  void adjustPin() {
    ref.read(panelStackProvider.notifier).pop();
  }

  // Cancel / discard: clear provider state and close the whole surface. Used
  // both by the pre-compose cancel button (stack empty, a no-op collapse) and
  // by compose's discard (X always clears the whole stack, so an edit-draft
  // discard lands on browse, not back on Drafts).
  void cancelCreate() {
    ref.read(composeProvider.notifier).cancel();
    ref.read(panelStackProvider.notifier).collapse();
    setState(() {
      _placed = false;
      _dragging = false;
    });
    _invalidDrop.value = null;
  }

  /// The two camera transitions the create-post surface owns.
  void _onDirectorChanged(MapDirector? prev, MapDirector director) {
    // Transition: composing → placing (user tapped "Adjust pin"). Restore the
    // placement framing; the pixel overlay resumes on the preserved _pinOffset.
    final wasComposing = prev != null && prev.composing;
    final nowPlacing = director.returnOnClose && !director.composing;
    if (wasComposing && nowPlacing) {
      // Zero insets before the panel-empty reset fires to avoid a redundant call.
      widget.onZeroPanelInsets();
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
        widget.engine.setCamera(
          lng: cam.lng,
          lat: cam.lat,
          zoom: cam.zoom,
          bearing: cam.bearing,
          pitch: cam.pitch,
          ease: widget.cameraEase,
        );
      }
    }
  }

  // ── Pin placement overlays (pixel space) ───────────────────────────────

  @override
  Widget build(BuildContext context) {
    // Gate on active && panel empty so the overlays hide once compose opens,
    // and on the placement settle so nothing draws against a camera still
    // flying to the framing.
    final active = ref.watch(composeProvider.select((s) => s.active));
    final panelEmpty = ref.watch(panelStackProvider.select((s) => s.isEmpty));
    if (!active || !panelEmpty || !_placementSettled) {
      return const SizedBox.shrink();
    }

    return Stack(
      children: [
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
    );
  }

  Widget _buildOptionsBar() {
    final submitting = ref.watch(composeProvider.select((s) => s.submitting));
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
              onPressed: cancelCreate,
            ),
            // Photo capture is offered once, in the compose panel. Whether pin
            // placement should get its own entry point is a flow decision, not
            // a gap to fill in passing.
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
}
