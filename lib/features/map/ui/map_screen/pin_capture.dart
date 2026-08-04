part of 'map_screen.dart';

// ── Pin placement ─────────────────────────────────────────────────────────

extension _PinCaptureSection on _MapScreenState {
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
      _beginPlacement(pos.latitude, pos.longitude);
      _setState(() => _placed = true);
    } finally {
      if (mounted) _setState(() => _fabLoading = false);
    }
  }

  void _onNudgeStart(DragStartDetails _) {
    if (!ref.read(createPostProvider).active) return;
    _setState(() => _dragging = true);
  }

  void _onNudgeUpdate(DragUpdateDetails d) {
    if (!ref.read(createPostProvider).active) return;
    _pinOffset.value += d.delta;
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
    _setState(() {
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
