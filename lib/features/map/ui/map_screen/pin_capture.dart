part of 'map_screen.dart';

// ── Pin placement ─────────────────────────────────────────────────────────

extension _PinCaptureSection on _MapScreenState {
  Offset get _screenCentre {
    final size = MediaQuery.of(context).size;
    return Offset(size.width / 2, size.height / 2);
  }

  /// Opens the placement surface at ([lat], [lng]) and flies the camera to the
  /// framing the pixel overlay is drawn against. Caller must have checked a
  /// live pose exists (see [_onPinFabTap]) — without one there is nothing to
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
    // Zero content insets during placement so the camera centre equals the
    // geometric _screenCentre that the overlay and _pinLatLng() assume.
    _lastAppliedInsetBottom = 0;
    _lastAppliedInsetTop = 0;
    _appliedContentInsets = EdgeInsets.zero;
    _mapPatinaKey.currentState?.setInsets(EdgeInsets.zero);
    ref.read(createPostProvider.notifier).beginCreate();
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
    final atFraming = _isAtPlacementFraming(
      _mapPatinaKey.currentState?.pose.value,
    );
    _setState(() => _placementSettled = atFraming);
    // Already there: the engine would emit no settle to un-gate the overlays,
    // so skip the write entirely rather than wait for an event that can't come.
    if (atFraming) return;
    _mapPatinaKey.currentState?.setCamera(
      lng: _anchorLng,
      lat: _anchorLat,
      zoom: _placementZoom,
      bearing: _placementBearing,
      pitch: 0,
      ease: _kCameraEaseDuration,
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

  // FAB tap: fetch a fresh one-shot high-accuracy position, fall back to the
  // last stream value if the plugin call fails or times out.
  Future<void> _onPinFabTap() async {
    if (_fabLoading) return;
    _setState(() => _fabLoading = true);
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
      // No live pose means the camera write would be dropped silently while
      // the overlay went on drawing against a framing the map never took —
      // a pin committed for a view the user never saw. Refuse instead.
      final pose = _mapPatinaKey.currentState?.pose.value;
      if (pose == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Map is still starting up…')),
          );
        }
        return;
      }
      _beginPlacement(pos.latitude, pos.longitude, pose);
      _setState(() => _placed = true);
    } finally {
      if (mounted) _setState(() => _fabLoading = false);
    }
  }

  void _onNudgeStart(DragStartDetails _) {
    if (!ref.read(createPostProvider).active) return;
    _setState(() => _dragging = true);
  }

  /// Moves the pin by the drag delta, clamped to the placement circle.
  ///
  /// Clamping the *stored* offset discards the overshoot each update, so a
  /// drag back inward moves the pin at once instead of retracing, and a drag
  /// along the wall re-projects each frame, sliding the pin around the edge.
  void _onNudgeUpdate(DragUpdateDetails d) {
    if (!ref.read(createPostProvider).active) return;
    _pinOffset.value = clampToCircle(
      _pinOffset.value + d.delta,
      _screenCentre,
      _ringRadiusPx,
    );
  }

  void _onNudgeEnd(DragEndDetails _) {
    if (!ref.read(createPostProvider).active) return;
    _setState(() => _dragging = false);
    final delta = _pinOffset.value - _screenCentre;
    final inRange = delta.distanceSquared <= _ringRadiusPx * _ringRadiusPx;
    if (inRange) {
      _lastValidOffset = _pinOffset.value;
      _setState(() => _placed = true);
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
      bearingDeg: -_placementBearing,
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
    ref.read(createPostProvider.notifier).commitPin(ll.lat, ll.lng);
    try {
      await ref.read(createPostProvider.notifier).saveDraft();
      if (mounted) {
        _setState(() {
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
      _setState(() {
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
      _setState(() {
        _placed = false;
        _dragging = false;
      });
      _invalidDrop.value = null;
      // Optimistically render the new post on the map (reconciled by the next
      // delta fetch), then open it — the same panel tapping its marker shows.
      if (id != null && lat != null && lng != null) {
        // A fresh compose's photo is on `cp.photo`; an edited draft's is on
        // the original post (removable during edit, never swapped — see
        // CreatePostState.photoCleared). CreatePostState.postType only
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
    _setState(() {
      _placed = false;
      _dragging = false;
    });
    _invalidDrop.value = null;
  }

  Future<void> _openProfile() async {
    final ok = await requireAuth(ref, reason: 'view your profile');
    if (ok && mounted) {
      ref.read(panelStackProvider.notifier).push(const ProfileEntry());
    }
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

  // ── Pin placement overlays (pixel space) ───────────────────────────────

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
