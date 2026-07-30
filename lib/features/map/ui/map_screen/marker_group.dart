/// The marker group's runtime: connector geometry solved per settle,
/// published through the sequencer, revealed after the placement-flicker
/// window.
library;

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show EdgeInsets;
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/camera_projection.dart';
import 'package:geo_social/core/engines/map_render/fade_table.dart';
import 'package:geo_social/core/engines/map_render/frame_solver.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/priority_window.dart';
import 'package:geo_social/core/models/post_type.dart';
import '../../map_debug.dart';
import '../connector_publish_sequencer.dart';
import '../map_layer_style.dart';
import '../marker/marker_style.dart';
import 'style_setup.dart' show offscreenOpacityExpression;

/// Owns the connector layer's whole lifecycle: solving each selected
/// cluster's connector geometry from a settled camera pose, sequencing the
/// GeoJSON write, and staging its reveal past MapLibre's placement-flicker
/// window. Constructed once per map session; every input is read through an
/// injected closure rather than captured, so this never risks acting on a
/// stale controller, selection or inset.
class MarkerGroup {
  MarkerGroup({
    required this.controller,
    required this.selectedClusters,
    required this.contentInsets,
    required this.devicePixelRatio,
    this.priorityWindow = const PriorityWindow(),
    this.fadeFalloffFraction = kFadeFalloffScreenFraction,
    this.fadeFloorOpacity = kFadeFloorOpacity,
  }) {
    _sequencer = ConnectorPublishSequencer(
      write: _writeConnectorSource,
      onLanded: _onLanded,
    );
  }

  /// The live map controller, or null before the map is created and after
  /// teardown.
  final MapLibreMapController? Function() controller;

  /// The clusters currently selected for preview — connector geometry is
  /// solved from these on every [publish].
  final List<MarkerCluster> Function() selectedClusters;

  /// The panel's currently applied content insets, folded into the
  /// projection so a connector lands where the card sits above the
  /// inset-reduced viewport.
  final EdgeInsets Function() contentInsets;

  /// The device pixel ratio [_logProjectionDrift] reconciles its screen-space
  /// comparison against.
  final double Function() devicePixelRatio;

  /// Classifies each marker's drawn frame against the screen priority
  /// window, feeding [publish]'s per-marker fade. The one construction site
  /// for every fade/window tunable, alongside [fadeFalloffFraction] and
  /// [fadeFloorOpacity].
  final PriorityWindow priorityWindow;

  /// The overhang distance, as a fraction of screen height, past which a
  /// faded marker reaches [fadeFloorOpacity]. See [buildFadeTable].
  final double fadeFalloffFraction;

  /// The opacity floor a faded marker never drops below. See
  /// [buildFadeTable].
  final double fadeFloorOpacity;

  // Routes every connector source write through a sequence number so a
  // write superseded before it lands (a hide racing a publish, or the
  // reverse) can't clobber a newer one — see ConnectorPublishSequencer.
  late final ConnectorPublishSequencer _sequencer;

  /// Delays the reveal until the renderer has finished placing the last write.
  Timer? _connectorTimer;

  /// The latest settle's seed id → opacity, read by every layer-property
  /// write this group makes — the card/dot writes in [_writeMarkerFade] and
  /// the connector writes in [_setConnectorDisplay] alike, so a retune never
  /// needs more than one place to land.
  Map<String, double> _fadeTable = const {};

  /// The sequencer's injected write — a no-op once the controller is gone
  /// (disposal, or a pending write landing after it), so a coalesced write
  /// dispatched post-teardown can't reach a dead controller.
  Future<void> _writeConnectorSource(Map<String, dynamic> source) {
    final c = controller();
    if (c == null) return Future.value();
    _connectorTimer?.cancel();
    _setConnectorDisplay(0.0, "none");
    return c.setGeoJsonSource(kConnectorSource, source);
  }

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
    final c = controller();
    if (c == null) return;
    await Future.wait([
      c.setLayerProperties(
        kConnectorLayer,
        connectorLayerProperties(opacity: opacity, visibility: visibility),
      ),
      c.setLayerProperties(
        kConnectorPointerLayer,
        connectorPointerLayerProperties(
          opacity: opacity,
          visibility: visibility,
        ),
      ),
    ]);
  }

  SymbolLayerProperties connectorLayerProperties({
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
      iconOpacity: _connectorOpacityExpression(opacity),
      visibility: visibility,
    );
  }

  SymbolLayerProperties connectorPointerLayerProperties({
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
      iconOpacity: _connectorOpacityExpression(opacity),
      visibility: visibility,
    );
  }

  /// The connector's own reveal factor ([opacity] — 0 while hidden or mid
  /// placement-flicker wait, 1 once revealed) multiplied by the current
  /// fade table, matched against each feature's own `seedId` property (the
  /// connector source's id space — unlike the card/dot source, a connector
  /// feature carries no top-level GeoJSON `id`). The one point either factor
  /// reaches the connector layers, so a fade retune and the reveal timer can
  /// never fight over which wrote last.
  Object _connectorOpacityExpression(double opacity) => [
    Expressions.multiply,
    opacity,
    _fadeMatchExpression([Expressions.get, 'seedId']),
  ];

  /// A `match` over [matchOn] against [_fadeTable], falling back to full
  /// opacity for any feature the table carries no entry for — a marker the
  /// window never classified this settle, or one gone from the source
  /// entirely by the time this expression is read. Collapses to the bare
  /// fallback when [_fadeTable] is empty (before any settle, or nothing
  /// selected): a `match` needs at least one label, and an all-fallback
  /// expression is just the fallback.
  Object _fadeMatchExpression(List<Object> matchOn) {
    if (_fadeTable.isEmpty) return 1.0;
    final arms = <Object>[];
    for (final entry in _fadeTable.entries) {
      arms
        ..add(entry.key)
        ..add(entry.value);
    }
    return [Expressions.match, matchOn, ...arms, 1.0];
  }

  /// Writes the current fade table into the card and dot layers — the two
  /// layers [publish] otherwise never touches, so unlike the connector
  /// layers' reveal writes above, this is their only runtime property write
  /// and must restate every property `style_setup.dart` gives them, not
  /// only opacity (`setLayerProperties` nulls whatever it isn't given).
  /// Matched against feature `id` — the card/dot source's id space, set from
  /// `SceneMarker.id` at `cardFeature`/`dotFeature` — never `seedId`, which
  /// only the connector source's features carry as a property.
  Future<void> _writeMarkerFade() async {
    final c = controller();
    if (c == null) return;
    final fade = _fadeMatchExpression(const [Expressions.id]);
    await Future.wait([
      c.setLayerProperties(
        kCardLayer,
        SymbolLayerProperties(
          iconImage: [Expressions.get, 'iconImage'],
          iconSize: 1,
          iconAnchor: 'bottom',
          iconTranslate: [0, -kMarkerStyle.cardFloatPx],
          iconTranslateAnchor: 'viewport',
          iconRotationAlignment: 'viewport',
          iconPitchAlignment: 'viewport',
          iconAllowOverlap: true,
          // The debug offscreen expression is set once at style load
          // (`style_setup.dart`) since it never used to need a runtime
          // write; now that fade needs one, it rides along and composes
          // with it by multiplication rather than the fade write
          // clobbering it.
          iconOpacity: kMapDebug
              ? [Expressions.multiply, fade, offscreenOpacityExpression]
              : fade,
          symbolZOrder: 'viewport-y',
        ),
      ),
      c.setLayerProperties(
        kMarkerDotLayer,
        CircleLayerProperties(
          circleRadius: kMapLayerStyle.groundDotRadiusPx,
          circleColor: markerColorHex(kMapLayerStyle.groundDotColor),
          circlePitchAlignment: 'map',
          circlePitchScale: 'map',
          circleOpacity: fade,
        ),
      ),
    ]);
  }

  /// Rebuilds the connector pieces for every selected marker from the
  /// settled pose and hands the result to the sequencer.
  ///
  /// Positions come from projecting each marker's seed and its centroid, so
  /// they are only valid for the pose that produced them — which is why
  /// [hide] clears the source the moment the camera moves rather than
  /// letting stale pieces drift.
  void publish(CameraPosition pos, Size viewportSize) {
    final insets = contentInsets();
    final projection = CameraProjection(
      targetLat: pos.target.latitude,
      targetLng: pos.target.longitude,
      zoom: pos.zoom,
      bearingDegrees: pos.bearing,
      tiltDegrees: pos.tilt,
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      insetTop: insets.top,
      insetBottom: insets.bottom,
      insetLeft: insets.left,
      insetRight: insets.right,
    );

    if (logProjectionDrift) {
      unawaited(_logProjectionDrift(projection));
    }

    final markers = [
      for (final cluster in selectedClusters())
        (
          seedId: cluster.seed.id,
          groundLat: cluster.seed.lat,
          groundLng: cluster.seed.lng,
          centroidLat: cluster.centroid.lat,
          centroidLng: cluster.centroid.lng,
          frameSize: cluster.seed.postType != PostType.textOnly
              ? kMarkerStyle.photoSize
              : kMarkerStyle.textSize,
        ),
    ];
    final classifications = <String, WindowClassification?>{};
    final features = solveConnectorFeatures(
      projection: projection,
      markers: markers,
      cardFloatPx: kMarkerStyle.cardFloatPx,
      style: kMarkerStyle.connectorGeometryStyle,
      onFrameSolved: (seedId, frame) => classifications[seedId] = priorityWindow
          .classify(frame.rect, viewportSize),
    );

    // A marker whose frame didn't solve at all (past the horizon) has no
    // entry here rather than a null one — `buildFadeTable` treats either the
    // same way (full opacity), but only markers actually being published
    // belong in the table at all.
    _fadeTable = buildFadeTable(
      {
        for (final marker in markers)
          marker.seedId: classifications[marker.seedId],
      },
      screenHeight: viewportSize.height,
      falloffFraction: fadeFalloffFraction,
      floorOpacity: fadeFloorOpacity,
    );
    unawaited(_writeMarkerFade());

    _sequencer.publish({
      'type': 'FeatureCollection',
      'features': _publishConnectorCalibration
          ? solveCalibrationFeatures(
              projection: projection,
              markers: markers,
              connectors: features,
              cardFloatPx: kMarkerStyle.cardFloatPx,
              connectorRunBucketsPx: kMarkerStyle.connectorRunBucketsPx,
            )
          : features,
    }, shown: features.isNotEmpty);
  }

  /// Pixel scale the connector's strip and corner images compose at.
  ///
  /// The device ratio on both platforms. The two plugins take different routes
  /// to it — iOS tags the bitmap with the screen scale (`UIImage(data:scale:)`)
  /// and Android strips density outright (`inScaled = false`, `inDensity = 0`)
  /// — but both land on the composed logical size, so neither needs a special
  /// case. Composing at 1 renders a screen-scale too small on iOS.
  double get connectorImageScale =>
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
  /// stays off outside of diagnosing connector placement. Public because the
  /// map screen's idle-counter print keys off the same diagnosis session.
  static const bool logProjectionDrift = false;

  /// Logs how far [CameraProjection] disagrees with the renderer's own
  /// projection, per selected marker, for the seed and the centroid separately.
  ///
  /// The connector's card end is positioned from the projected centroid and its
  /// ground end from the projected seed, so a disagreement that differs between
  /// those two points pulls the line away from the card it is meant to meet.
  /// Screen position scales with zoom, so a relative error stays invisible when
  /// zoomed out and becomes pixels when zoomed in.
  Future<void> _logProjectionDrift(CameraProjection projection) async {
    final c = controller();
    if (c == null) return;
    final clusters = selectedClusters();
    if (clusters.isEmpty) return;

    final coords = <LatLng>[];
    for (final cluster in clusters) {
      coords
        ..add(LatLng(cluster.seed.lat, cluster.seed.lng))
        ..add(LatLng(cluster.centroid.lat, cluster.centroid.lng));
    }
    final native = await c.toScreenLocationBatch(coords);
    if (controller() == null) return;

    // seam: the Android plugin answers in device pixels where iOS answers in
    // logical ones, so only one platform needs the ratio divided back out.
    final ratio = devicePixelRatio();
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
  void hide() => _sequencer.hide();

  /// Cancels the reveal timer — called from map_screen's own [State.dispose].
  void dispose() => _connectorTimer?.cancel();
}
