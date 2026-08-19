part of 'map_screen.dart';

// ── Camera ─────────────────────────────────────────────────────────────────

extension _CameraSection on _MapScreenState {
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

  /// Attaches this screen's pose/settle listeners to the mounted
  /// [MapPatinaState] the first time it exists. The [_mapPatinaKey]'s target
  /// isn't available on the first frame or two — [MapScreen.build] gates the
  /// mount on the (async) cache-dir resolution — so this re-arms itself via
  /// a post-frame callback until it is. [MapPatinaState.pose]/[settledPose]
  /// are `ValueNotifier`s owned by the state, which survives engine
  /// recreation (backgrounding etc.) — so, unlike the engine pointer itself,
  /// this only ever needs to run once for the whole widget lifetime.
  void _ensureMapPatinaListenersAttached() {
    if (_mapPatinaListenersAttached) return;
    final state = _mapPatinaKey.currentState;
    if (state == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureMapPatinaListenersAttached();
      });
      return;
    }
    _mapPatinaListenersAttached = true;
    state.pose.addListener(_onPoseChanged);
    state.settledPose.addListener(_onSettledPoseChanged);
    // Far cells change only on a fetch, so a list that landed before this
    // state existed would never reach the engine on the watch alone.
    state.setPatinaCells(patinaCellsFor(ref.read(mapDataProvider).far));
    // The package hook stays unwired (and free) when logging is off --
    // cameraLog.enabled is the same on/off switch main.dart's sink wiring
    // uses.
    if (cameraLog.enabled) state.onDiagnostics = cameraLog.recordEngine;
  }

  void _detachMapPatinaListeners() {
    final state = _mapPatinaKey.currentState;
    state?.pose.removeListener(_onPoseChanged);
    state?.settledPose.removeListener(_onSettledPoseChanged);
  }

  /// Unprojects the viewport's four screen corners through
  /// [MapPatinaState.unprojectPoints] (synchronous) into ground/screen corner
  /// pairs and the lat/lng box they bound. Null with no live engine.
  _CornerCapture? _captureViewportCorners(Size viewportSize) {
    final state = _mapPatinaKey.currentState;
    if (state == null) return null;
    final w = viewportSize.width;
    final h = viewportSize.height;
    final screen = Float64List.fromList([0, 0, w, 0, 0, h, w, h]);
    final lngLat = state.unprojectPoints(screen);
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
    ref.read(cameraStrictViewportProvider.notifier).update(capture.bounds);
    ref.read(cameraViewportProvider.notifier).update(padded);
  }

  /// Camera-settle chain: publishes [settledCameraPoseProvider] and
  /// [viewQuadProvider], recomputes the viewport cull bounds, and confirms
  /// the cluster bin/ladder settle.
  void _onSettledPoseChanged() {
    final pose = _mapPatinaKey.currentState?.settledPose.value;
    if (pose == null) return;
    settleProfiler.beginSettle(zoom: pose.zoom);
    _cameraSettled = true;

    // Un-gates the placement overlays once the camera has actually reached
    // the framing they are drawn against (see [_placementSettled]). Guarded
    // so an ordinary browse settle never rebuilds this screen for nothing.
    if (!_placementSettled && ref.read(createPostProvider).active) {
      _setState(() => _placementSettled = true);
    }

    // Same un-gate for the compose marker preview, keyed on pinLat rather
    // than active/panelOpen directly -- pinLat is exposed only while
    // composing, the same idiom the director's own transition checks use.
    if (!_composeSettled && ref.read(mapDirectorProvider).pinLat != null) {
      _setState(() => _composeSettled = true);
    }

    if (ref.read(mapDirectorProvider).drillScope != null) {
      final requested = _lastDrillFitRequest;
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

    final viewportSize = MediaQuery.of(context).size;
    ref.read(settledCameraPoseProvider.notifier).update((
      targetLat: pose.lat,
      targetLng: pose.lng,
      zoom: pose.zoom,
      bearingDegrees: pose.bearing,
      tiltDegrees: pose.pitch,
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      insetTop: _appliedContentInsets.top,
      insetBottom: _appliedContentInsets.bottom,
      insetLeft: _appliedContentInsets.left,
      insetRight: _appliedContentInsets.right,
    ));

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
    ref.read(clustersProvider.notifier).markCameraIdle();

    // patina-migration: phase 4 (markers) adds _markerGroup.publish here;
    // phase 5 (patina) adds patinaVectorOverlayProvider.onCameraIdle here.
    final capture = _captureViewportCorners(viewportSize);
    if (capture == null) return;
    ref.read(viewQuadProvider.notifier).update(capture.pairs);
    _lastRealRegion = capture.bounds;
    _zoomAtFetch = pose.zoom;
    final padded = padBounds(capture.bounds, kCullPadFraction);
    _lastWrittenPad = padded;
    ref.read(cameraStrictViewportProvider.notifier).update(capture.bounds);
    ref.read(cameraViewportProvider.notifier).update(padded);
  }

  /// Centres the camera on the user's last known location once a live pose
  /// and a location fix are both available, whichever lands second.
  /// [_hasCentredOnUser] is a one-shot latch: once it fires, nothing here
  /// touches the camera again, so any panning the user does afterwards
  /// stands.
  void _maybeCentreOnUser() {
    if (_hasCentredOnUser) return;
    if (_mapPatinaKey.currentState?.pose.value == null) return;
    final pos = ref.read(locationProvider).value;
    if (pos == null) return;
    _hasCentredOnUser = true;
    _mapPatinaKey.currentState?.setCamera(
      lng: pos.longitude,
      lat: pos.latitude,
      zoom: 14,
      ease: _kCameraEaseDuration,
    );
  }

  /// Fires on every render tick while the camera is moving. Updates the HUD
  /// notifiers and the cluster ladder's busy latch every tick; the viewport
  /// cull only does real work ([_recomputeViewportBounds]) once the cheap
  /// [approximateLiveBounds] check says the last-written pad has been
  /// outrun — [unprojectPoints] is synchronous but still not a hot-path call
  /// (mallocs native buffers per use), so this keeps it off the per-tick
  /// path.
  void _onPoseChanged() {
    final pose = _mapPatinaKey.currentState?.pose.value;
    if (pose == null) return;
    _maybeCentreOnUser();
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
    // patina-migration: phase 4 (markers) adds _markerGroup.hide() here.
    _bearingNotifier.value = pose.bearing;
    _pitchNotifier.value = pose.pitch;
    _zoomNotifier.value = pose.zoom;
    final viewportSize = MediaQuery.of(context).size;
    _distNotifier.value = cameraDistanceMetres(
      zoom: pose.zoom,
      latDeg: pose.lat,
      viewportHeightPx: viewportSize.height,
    );
    // Pauses the ladder drain for the gesture's duration (see
    // ClustersNotifier.markCameraBusy). Above the cull's early returns, so a
    // bin crossing swaps the display even before the next settle.
    ref.read(clustersProvider.notifier).markCameraBusy();
    _evaluateClusterBin(zoom: pose.zoom, latDeg: pose.lat);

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

  /// Feeds one [locationProvider] fix to [MapPatinaState.setLocation] --
  /// the engine's accuracy circle and the puck's own screen point both
  /// follow from here. [Position.heading] only means anything in motion and
  /// reads negative/invalid at rest, so an invalid value crosses as no
  /// heading rather than a bogus cone direction. Never cleared: the last
  /// fix stands even if the stream errors or the app loses a fix, same as
  /// [_recentre]'s own read of [locationProvider].
  void _feedLocationFix(Position position) {
    final heading = position.heading;
    _mapPatinaKey.currentState?.setLocation(
      lng: position.longitude,
      lat: position.latitude,
      accuracyM: position.accuracy,
      headingDeg: heading.isFinite && heading >= 0 ? heading : null,
    );
  }

  void _recentre() {
    final position = ref.read(locationProvider).value;
    if (position == null) return;
    _mapPatinaKey.currentState?.setCamera(
      lng: position.longitude,
      lat: position.latitude,
      ease: _kCameraEaseDuration,
    );
  }

  /// Tap-step for the pitch control — tilt only, bearing untouched. The
  /// stops [_pitchStops] steps through already top out at
  /// [kPitchGlyphMaxTiltDegrees]; the clamp is a defensive restatement of the
  /// app's own 60° pitch policy, not a correction.
  void _cyclePitch() {
    final pose = _mapPatinaKey.currentState?.pose.value;
    if (pose == null) return;
    _mapPatinaKey.currentState?.setCamera(
      pitch: nextPitchStop(
        pose.pitch,
        stops: _pitchStops,
      ).clamp(0.0, kPitchGlyphMaxTiltDegrees),
      ease: _kCameraEaseDuration,
    );
  }

  /// Tap-reset for the zoom control — zoom only, target untouched.
  void _resetZoom() => _mapPatinaKey.currentState?.setCamera(
    zoom: kMinZoom,
    ease: _kCameraEaseDuration,
  );

  /// Tap-reset for the compass control — bearing only, tilt untouched.
  void _resetCompass() => _mapPatinaKey.currentState?.setCamera(
    bearing: 0,
    ease: _kCameraEaseDuration,
  );

  /// Start value for the pitch hold. Partial writes leave unspecified fields
  /// untouched at the engine, so no target/zoom pinning is needed.
  double _pitchHoldStart() =>
      _mapPatinaKey.currentState?.pose.value?.pitch ?? 0.0;

  /// Live camera write during a pitch hold-drag — instant (`ease: null`) for
  /// 1:1 feel.
  void _onPitchDrag(double tilt) => _mapPatinaKey.currentState?.setCamera(
    pitch: tilt.clamp(0.0, kPitchGlyphMaxTiltDegrees),
    ease: null,
  );

  /// Start value for the zoom hold — see [_pitchHoldStart]'s doc on why no
  /// target pinning is needed here either.
  double _zoomHoldStart() =>
      _mapPatinaKey.currentState?.pose.value?.zoom ?? kMinZoom;

  /// Live camera write during a zoom hold-drag, instant like [_onPitchDrag].
  void _onZoomDrag(double zoom) =>
      _mapPatinaKey.currentState?.setCamera(zoom: zoom, ease: null);

  /// Start value for the compass hold — see [_pitchHoldStart]'s doc on why no
  /// target pinning is needed here either.
  double _bearingHoldStart() =>
      _mapPatinaKey.currentState?.pose.value?.bearing ?? 0.0;

  /// Live camera write during a compass hold-drag. [bearing] is the engine's
  /// unbounded accumulated value (can exceed 0-360 in either direction);
  /// normalised before it reaches the camera write.
  void _onCompassDrag(double bearing) => _mapPatinaKey.currentState?.setCamera(
    bearing: wrapDegrees(bearing),
    ease: null,
  );
}
