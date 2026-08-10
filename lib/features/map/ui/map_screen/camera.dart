part of 'map_screen.dart';

// ── Camera ─────────────────────────────────────────────────────────────────

extension _CameraSection on _MapScreenState {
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

  /// Reports a camera hold's start into the latch of concurrently active
  /// holds. The first hold hides the connectors immediately: each tick's
  /// moveCamera write fires its own native idle, which would otherwise
  /// republish mid-gesture hundreds of times over one hold.
  void _onCameraHoldBegin() {
    _activeCameraHolds++;
    if (_activeCameraHolds == 1) _markerGroup.hide();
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
    _setState(() => _markersHidden = !_markersHidden);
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
    await c.setGeoJsonSource(
      kCandidacyQuadSource,
      _bandsShown && pairs != null
          ? featureCollection([
              viewQuadFeature(
                paddedCandidacyQuad(
                  quadFromCornerPairs(pairs),
                  factor: kDefaultCandidacyQuadPaddingFactor,
                  tiltDegrees: c.cameraPosition?.tilt ?? 0.0,
                  maxTiltDegrees: kPitchGlyphMaxTiltDegrees,
                ),
              ),
            ])
          : emptyFc(),
    );
  }

  Future<void> _toggleViewQuadBands() async {
    _setState(() => _bandsShown = !_bandsShown);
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
    _setState(() => _captureFrozen = frozen);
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

  // patina-migration: phase 1 (camera) rewires this onto MapPatina's
  // settledPose listenable — MapPatina's mount has no onCameraIdle callback,
  // so nothing calls this with the old widget gone.
  // ignore: unused_element
  Future<void> _onCameraIdle() async {
    if (_controller == null || !_styleLoaded) return;
    if (MarkerGroup.logProjectionDrift) {
      debugPrint('connector-callback idle #${++_idleCount} move=$_moveCount');
    }
    settleProfiler.beginSettle();
    _cameraSettled = true;
    final pos = _controller!.cameraPosition;
    final viewportSize = MediaQuery.of(context).size;
    if (pos != null && _connectorsSettled) {
      _firstConnectorsPublished = true;
      _markerGroup.publish(pos, viewportSize);
    }
    if (pos != null) {
      ref.read(settledCameraPoseProvider.notifier).update((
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
      ));
    }

    final zoom = pos?.zoom ?? kInitialZoom;
    final latDeg = pos?.target.latitude ?? kClusterBinReferenceLatDeg;
    _pitchNotifier.value = pos?.tilt ?? 0.0;
    _bearingNotifier.value = pos?.bearing ?? 0.0;
    _zoomNotifier.value = zoom;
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
            (lat: pos.target.latitude, lng: pos.target.longitude),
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
  // patina-migration: phase 1 (camera) rewires this onto MapPatina's pose
  // listenable — nothing calls it with the old widget gone.
  // ignore: unused_element
  void _onCameraMove(CameraPosition position) {
    if (_controller == null || !_styleLoaded) return;
    _moveCount++;
    _cameraSettled = false;
    _markerGroup.hide();
    // The camera glyphs are always on screen, so they track live mid-gesture
    // rather than waiting for camera idle — including during a hold-drag's own
    // moveCamera writes, which fire this callback.
    _bearingNotifier.value = position.bearing;
    _pitchNotifier.value = position.tilt;
    _zoomNotifier.value = position.zoom;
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

  /// Tap-step for the pitch control — tilt only, bearing untouched.
  void _cyclePitch() {
    final camera = _controller?.cameraPosition;
    if (camera == null) return;
    final newCameraPosition = CameraPosition(
      bearing: camera.bearing,
      target: camera.target,
      tilt: nextPitchStop(camera.tilt, stops: _pitchStops),
      zoom: camera.zoom,
    );
    _controller?.animateCamera(
      CameraUpdate.newCameraPosition(newCameraPosition),
    );
  }

  /// Tap-reset for the zoom control — zoom only, target untouched.
  void _resetZoom() =>
      _controller?.animateCamera(CameraUpdate.zoomTo(kMinZoom));

  /// Tap-reset for the compass control — bearing only, tilt untouched.
  void _resetCompass() => _controller?.animateCamera(CameraUpdate.bearingTo(0));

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

  /// Start value for the zoom hold; also anchors the camera's target for the
  /// duration of it.
  double _zoomHoldStart() {
    final camera = _controller?.cameraPosition;
    _zoomHoldTarget = camera?.target;
    return camera?.zoom ?? kMinZoom;
  }

  /// Live camera write during a zoom hold-drag, with the target pinned for the
  /// same reason [_onPitchDrag] pins its own.
  void _onZoomDrag(double zoom) {
    final camera = _controller?.cameraPosition;
    if (camera == null) return;
    _controller?.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: _zoomHoldTarget ?? camera.target,
          zoom: zoom,
          bearing: camera.bearing,
          tilt: camera.tilt,
        ),
      ),
    );
  }

  /// Live camera write during a compass hold-drag. [bearing] is the engine's
  /// unbounded accumulated value (can exceed 0-360 in either direction);
  /// normalised before it reaches the native camera.
  void _onCompassDrag(double bearing) =>
      _controller?.moveCamera(CameraUpdate.bearingTo(wrapDegrees(bearing)));
}
