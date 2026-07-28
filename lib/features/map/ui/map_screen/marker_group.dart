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
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/models/post_type.dart';
import '../connector_publish_sequencer.dart';
import '../marker/connector_elbow.dart';
import '../marker/marker_style.dart';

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

  // Routes every connector source write through a sequence number so a
  // write superseded before it lands (a hide racing a publish, or the
  // reverse) can't clobber a newer one — see ConnectorPublishSequencer.
  late final ConnectorPublishSequencer _sequencer;

  /// Delays the reveal until the renderer has finished placing the last write.
  Timer? _connectorTimer;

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
      iconOpacity: opacity,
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
      iconOpacity: opacity,
      visibility: visibility,
    );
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

    final features = <Map<String, dynamic>>[];
    for (final cluster in selectedClusters()) {
      final ground = projection.project(cluster.seed.lat, cluster.seed.lng);
      final centroid = projection.project(
        cluster.centroid.lat,
        cluster.centroid.lng,
      );
      // The card's float is a ground-applied translate (measured, connector
      // probes), so its drawn foot is not simply cardFloatPx above the
      // projected centroid — it foreshortens under tilt exactly as the
      // renderer's own translated matrix does.
      final cardScreen = projection.groundTranslatedProject(
        cluster.centroid.lat,
        cluster.centroid.lng,
        dxViewportPx: 0,
        dyViewportPx: -kMarkerStyle.cardFloatPx,
      );
      if (ground == null || centroid == null || cardScreen == null) continue;
      final cardScale = projection.symbolPerspectiveScale(cardScreen.sy);
      features.addAll(
        connectorFeatures(
          seedId: cluster.seed.id,
          groundScreen: ground,
          // Each piece is emitted at the ground coordinate under its own screen
          // position, so none of them needs an icon-offset for the perspective
          // to distort.
          // The pointer is emitted at this coordinate rather than at its own,
          // so its offset is scaled by whatever the card's is.
          cardAnchorLat: cluster.centroid.lat,
          cardAnchorLng: cluster.centroid.lng,
          unproject: projection.unproject,
          symbolPerspectiveScale: projection.symbolPerspectiveScale,
          cardScreen: cardScreen,
          emissionDivisor: _connectorEmissionDivisor(cardScale),
          // Screen depth, shared by every piece so one connector sorts as a
          // unit against other markers.
          sortKey: centroid.sy,
          frameSize: cluster.seed.postType != PostType.textOnly
              ? kMarkerStyle.photoSize
              : kMarkerStyle.textSize,
        ),
      );
    }

    _sequencer.publish({
      'type': 'FeatureCollection',
      'features': _publishConnectorCalibration
          ? _calibrationFeatures(projection, features)
          : features,
    }, shown: features.isNotEmpty);
  }

  /// Divisor the emitted pointer offset is divided by, so the renderer's own
  /// re-scaling of a symbol's offset lands it back at the screen-pixel vector
  /// the geometry solved for. iOS scales a symbol's stored offset by the same
  /// ratio it scales its image ([cardScale], cancelling exactly); Android
  /// draws the offset 1:1 at every depth regardless (measured, connector
  /// probes — `marker-native-layers-handoff.md`, "Renderer behaviour").
  double _connectorEmissionDivisor(double cardScale) =>
      Platform.isIOS ? cardScale : 1.0;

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

  /// The real connectors, plus a short tick placed at the exact coordinate each
  /// pointer is placed at.
  ///
  /// The tick and the pointer go through one placement path and differ only in
  /// which image they name, so comparing them separates the two things that look
  /// identical on screen:
  ///
  /// - **Tick and arrow coincide, both sitting off the card's edge** — placement
  ///   is right and the card is not drawn where the geometry believes it is, so
  ///   the fault is in the card's own size or position.
  /// - **Tick and arrow diverge** — placement is right and the arrow's own image
  ///   is at fault: its canvas, its centring, or how `icon-size` scales it.
  ///
  /// Either way the answer is read off a screenshot rather than inferred.
  List<Map<String, dynamic>> _calibrationFeatures(
    CameraProjection projection,
    List<Map<String, dynamic>> connectors,
  ) {
    final ticks = <Map<String, dynamic>>[];

    void tick(double sx, double sy) {
      final at = projection.unproject(sx, sy);
      if (at == null) return;
      ticks.add({
        'type': 'Feature',
        'id': 'tick-${ticks.length}',
        'geometry': {
          'type': 'Point',
          'coordinates': [at.lng, at.lat],
        },
        'properties': {
          'seedId': 'calibration',
          'iconImage': connectorRunImageName(
            kMarkerStyle.connectorRunBucketsPx.first,
          ),
          'iconScale': 1.0 / projection.symbolPerspectiveScale(sy),
          'iconRotate': 0,
          'sortKey': 1e9,
        },
      });
    }

    for (final cluster in selectedClusters()) {
      final centroid = projection.project(
        cluster.centroid.lat,
        cluster.centroid.lng,
      );
      if (centroid == null) continue;

      final frame = cluster.seed.postType != PostType.textOnly
          ? kMarkerStyle.photoSize
          : kMarkerStyle.textSize;
      final scale = projection.symbolPerspectiveScale(centroid.sy);
      final bottom = centroid.sy - kMarkerStyle.cardFloatPx;
      final halfWidth = frame.width * scale / 2;
      final top = bottom - frame.height * scale;

      // The four corners of the rectangle the geometry believes the frame
      // occupies. They should land exactly on the frame's visible corners; any
      // daylight between them is the frame being a different size than assumed,
      // which is what would put the arrow off its edge.
      for (final x in [centroid.sx - halfWidth, centroid.sx + halfWidth]) {
        for (final y in [top, bottom]) {
          tick(x, y);
        }
      }
    }
    return [...connectors, ...ticks];
  }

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
