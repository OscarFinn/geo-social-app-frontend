/// A [MapLibrePlatform] test double, ported from `maplibre_gl`'s own
/// `test/helpers/fake_platform.dart` (not exported by the package, so not
/// importable directly) onto this repo's needs: recorded calls carry
/// `belowLayerId`/`enableInteraction` too (`addFillLayer`/`addLineLayer`
/// also carry `filter`), [toLatLng] throws by default so
/// `PatinaVectorBinding.capturePatinaCornerPairs`'s real-unprojection path
/// deterministically falls back to `getVisibleRegion`'s own bounds rather
/// than needing a consistent lat/lng projection model here, and
/// [toScreenLocationBatch] answers one placeholder point per input rather
/// than always empty, so a caller zipping its result back against the input
/// list (`map_screen`'s connector-drift log) doesn't index past the end.
///
/// Registering [MapLibrePlatform.createInstance] to return an instance of
/// this class before pumping a widget that mounts a real `MapLibreMap` lets
/// a `flutter test` drive the exact same controller lifecycle production
/// does — `buildView`'s [triggerPlatformViewCreated] flag stands in for the
/// native platform view finishing creation, and [onCameraIdlePlatform]/
/// [onMapStyleLoadedPlatform] stand in for the native side's own camera-idle
/// and style-loaded events — so `map_screen`'s real `_onMapCreated`/
/// `_onStyleLoaded`/`_onCameraIdle` all run against a real
/// [MapLibreMapController], with every platform call recorded here instead
/// of crossing a real platform channel.
library;

import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// One recorded call: the method name plus its positional/named arguments,
/// for a test to filter and assert against.
class PlatformCall {
  PlatformCall(
    this.method, [
    this.positionalArgs = const [],
    this.namedArgs = const {},
  ]);

  final String method;
  final List<dynamic> positionalArgs;
  final Map<String, dynamic> namedArgs;

  @override
  String toString() => 'PlatformCall($method, $positionalArgs, $namedArgs)';
}

class FakeMapLibrePlatform extends MapLibrePlatform {
  final calls = <PlatformCall>[];

  void reset() => calls.clear();

  List<PlatformCall> callsFor(String method) =>
      calls.where((c) => c.method == method).toList();

  bool wasCalled(String method) => calls.any((c) => c.method == method);

  /// Whether [buildView] should call [onPlatformViewCreated] the first time
  /// it runs — the fake's stand-in for the native platform view finishing
  /// creation. Fires once only: `_MapLibreMapState.build()` calls
  /// `buildView` again on every widget rebuild (a live host screen rebuilds
  /// often), and the real platform view is only ever created once per
  /// `MapLibreMap` element — a second `onPlatformViewCreated` call would
  /// complete the state's completer twice.
  bool triggerPlatformViewCreated = false;
  bool _viewCreated = false;

  Map<String, dynamic>? lastCreationParams;

  @override
  Widget buildView(
    Map<String, dynamic> creationParams,
    OnPlatformViewCreatedCallback onPlatformViewCreated,
    Set<Factory<OneSequenceGestureRecognizer>>? gestureRecognizers,
  ) {
    lastCreationParams = creationParams;
    calls.add(PlatformCall('buildView', [creationParams]));
    if (triggerPlatformViewCreated && !_viewCreated) {
      _viewCreated = true;
      onPlatformViewCreated(0);
    }
    // Fills its incoming constraints, matching how a real platform view
    // (AndroidView/UiKitView) sizes itself. map_screen's content Stack has no
    // other non-positioned child, so a zero-sized placeholder here would
    // collapse the Stack to (0, 0) and misplace every Positioned overlay it
    // contains — invisible until a test drives a real gesture against one.
    return const SizedBox.expand();
  }

  @override
  Future<void> initPlatform(int id) async {
    calls.add(PlatformCall('initPlatform', [id]));
  }

  @override
  Future<CameraPosition?> updateMapOptions(
    Map<String, dynamic> optionsUpdate,
  ) async {
    calls.add(PlatformCall('updateMapOptions', [optionsUpdate]));
    return null;
  }

  @override
  Future<bool?> animateCamera(
    CameraUpdate cameraUpdate, {
    Duration? duration,
  }) async {
    calls.add(
      PlatformCall('animateCamera', [cameraUpdate], {'duration': duration}),
    );
    return true;
  }

  @override
  Future<bool?> moveCamera(CameraUpdate cameraUpdate) async {
    calls.add(PlatformCall('moveCamera', [cameraUpdate]));
    return true;
  }

  @override
  Future<void> updateMyLocationTrackingMode(
    MyLocationTrackingMode myLocationTrackingMode,
  ) async {
    calls.add(
      PlatformCall('updateMyLocationTrackingMode', [myLocationTrackingMode]),
    );
  }

  @override
  Future<void> matchMapLanguageWithDeviceDefault() async {}

  @override
  void resizeWebMap() {}

  @override
  void forceResizeWebMap() {}

  @override
  Future<void> updateContentInsets(EdgeInsets insets, bool animated) async {
    calls.add(
      PlatformCall('updateContentInsets', [insets], {'animated': animated}),
    );
  }

  @override
  Future<void> setMapLanguage(String language) async {}

  @override
  Future<void> setTelemetryEnabled(bool enabled) async {}

  @override
  Future<bool> getTelemetryEnabled() async => false;

  @override
  Future<void> setMaximumFps(int fps) async {}

  @override
  Future<void> forceOnlineMode() async {}

  @override
  Future<bool> easeCamera(
    CameraUpdate cameraUpdate, {
    Duration? duration,
    CameraAnimationInterpolation? interpolation,
  }) async {
    calls.add(PlatformCall('easeCamera', [cameraUpdate]));
    return true;
  }

  @override
  Future<CameraPosition?> queryCameraPosition() async => null;

  @override
  Future<bool> editGeoJsonSource(String id, String data) async => true;

  @override
  Future<bool> editGeoJsonUrl(String id, String url) async => true;

  @override
  Future<bool> setLayerFilter(String layerId, String filter) async => true;

  @override
  Future<String?> getStyle() async => null;

  @override
  Future<void> setCustomHeaders(
    Map<String, String> headers,
    List<String> filter,
  ) async {}

  @override
  Future<Map<String, String>> getCustomHeaders() async => {};

  @override
  Future<List> queryRenderedFeatures(
    Point<double> point,
    List<String> layerIds,
    List<Object>? filter,
  ) async => [];

  @override
  Future<List> queryRenderedFeaturesInRect(
    Rect rect,
    List<String> layerIds,
    String? filter,
  ) async => [];

  @override
  Future<List> querySourceFeatures(
    String sourceId,
    String? sourceLayerId,
    List<Object>? filter,
  ) async => [];

  @override
  Future invalidateAmbientCache() async {}

  @override
  Future clearAmbientCache() async {}

  @override
  Future<LatLng?> requestMyLocationLatLng() async => null;

  /// [getVisibleRegion]'s result — settable per test; defaults to a small
  /// box straddling the origin.
  LatLngBounds visibleRegionResult = LatLngBounds(
    southwest: const LatLng(-1, -1),
    northeast: const LatLng(1, 1),
  );

  @override
  Future<LatLngBounds> getVisibleRegion() async {
    calls.add(PlatformCall('getVisibleRegion'));
    return visibleRegionResult;
  }

  @override
  Future<void> addImage(
    String name,
    Uint8List bytes, [
    bool sdf = false,
  ]) async {
    calls.add(PlatformCall('addImage', [name, sdf]));
  }

  @override
  Future<void> addImageSource(
    String imageSourceId,
    Uint8List bytes,
    LatLngQuad coordinates,
  ) async {
    calls.add(PlatformCall('addImageSource', [imageSourceId]));
  }

  @override
  Future<void> updateImageSource(
    String imageSourceId,
    Uint8List? bytes,
    LatLngQuad? coordinates,
  ) async {
    calls.add(PlatformCall('updateImageSource', [imageSourceId]));
  }

  @override
  Future<void> addLayer(
    String imageLayerId,
    String imageSourceId,
    double? minzoom,
    double? maxzoom,
  ) async {
    calls.add(PlatformCall('addLayer', [imageLayerId, imageSourceId]));
  }

  @override
  Future<void> addLayerBelow(
    String imageLayerId,
    String imageSourceId,
    String belowLayerId,
    double? minzoom,
    double? maxzoom,
  ) async {
    calls.add(
      PlatformCall('addLayerBelow', [
        imageLayerId,
        imageSourceId,
        belowLayerId,
      ]),
    );
  }

  @override
  Future<void> removeLayer(String layerId) async {
    calls.add(PlatformCall('removeLayer', [layerId]));
  }

  @override
  Future<List> getLayerIds() async => [];

  @override
  Future<List> getSourceIds() async => [];

  @override
  Future<void> setFilter(String layerId, dynamic filter) async {}

  @override
  Future<dynamic> getFilter(String layerId) async => null;

  @override
  Future<Point> toScreenLocation(LatLng latLng) async => const Point(0, 0);

  @override
  Future<List<Point>> toScreenLocationBatch(Iterable<LatLng> latLngs) async => [
    for (final _ in latLngs) const Point(0, 0),
  ];

  /// [toLatLng]'s implementation — throws by default so
  /// `capturePatinaCornerPairs`'s real-unprojection attempt fails and it
  /// falls back to deriving corner pairs from [getVisibleRegion]'s own
  /// bounds, which is always self-consistent (no span-mismatch assert risk).
  /// Settable for a test that specifically needs a real projection.
  Future<LatLng> Function(Point screenLocation) toLatLngImpl = (_) =>
      throw UnimplementedError(
        'FakeMapLibrePlatform.toLatLng throws by default; set toLatLngImpl '
        'for a test needing a real unprojection.',
      );

  @override
  Future<LatLng> toLatLng(Point screenLocation) => toLatLngImpl(screenLocation);

  @override
  Future<double> getMetersPerPixelAtLatitude(double latitude) async => 1.0;

  @override
  Future<void> addGeoJsonSource(
    String sourceId,
    Map<String, dynamic> geojson, {
    String? promoteId,
  }) async {
    calls.add(
      PlatformCall(
        'addGeoJsonSource',
        [sourceId, geojson],
        {'promoteId': promoteId},
      ),
    );
  }

  @override
  Future<void> setGeoJsonSource(
    String sourceId,
    Map<String, dynamic> geojson,
  ) async {
    calls.add(PlatformCall('setGeoJsonSource', [sourceId, geojson]));
  }

  @override
  Future<void> setCameraBounds({
    required double west,
    required double north,
    required double south,
    required double east,
    required int padding,
  }) async {}

  @override
  Future<void> setFeatureForGeoJsonSource(
    String sourceId,
    Map<String, dynamic> geojsonFeature,
  ) async {}

  @override
  Future<void> setFeatureState(
    String sourceId,
    String featureId,
    Map<String, dynamic> state, {
    String? sourceLayer,
  }) async {}

  @override
  Future<void> removeFeatureState(
    String sourceId, {
    String? featureId,
    String? stateKey,
    String? sourceLayer,
  }) async {}

  @override
  Future<Map<String, dynamic>?> getFeatureState(
    String sourceId,
    String featureId, {
    String? sourceLayer,
  }) async => null;

  @override
  Future<void> removeSource(String sourceId) async {
    calls.add(PlatformCall('removeSource', [sourceId]));
  }

  @override
  Future<void> addSymbolLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async {
    calls.add(
      PlatformCall(
        'addSymbolLayer',
        [sourceId, layerId, properties],
        {'belowLayerId': belowLayerId, 'enableInteraction': enableInteraction},
      ),
    );
  }

  @override
  Future<void> addLineLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async {
    calls.add(
      PlatformCall(
        'addLineLayer',
        [sourceId, layerId, properties],
        {
          'belowLayerId': belowLayerId,
          'enableInteraction': enableInteraction,
          'filter': filter,
        },
      ),
    );
  }

  @override
  Future<void> setLayerProperties(
    String layerId,
    Map<String, dynamic> properties,
  ) async {
    calls.add(PlatformCall('setLayerProperties', [layerId, properties]));
  }

  @override
  Future<void> addCircleLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async {
    calls.add(
      PlatformCall(
        'addCircleLayer',
        [sourceId, layerId, properties],
        {'belowLayerId': belowLayerId, 'enableInteraction': enableInteraction},
      ),
    );
  }

  @override
  Future<void> addFillLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async {
    calls.add(
      PlatformCall(
        'addFillLayer',
        [sourceId, layerId, properties],
        {
          'belowLayerId': belowLayerId,
          'enableInteraction': enableInteraction,
          'filter': filter,
        },
      ),
    );
  }

  @override
  Future<void> addFillExtrusionLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async {
    calls.add(
      PlatformCall('addFillExtrusionLayer', [sourceId, layerId, properties]),
    );
  }

  @override
  Future<void> addRasterLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
  }) async {
    calls.add(
      PlatformCall(
        'addRasterLayer',
        [sourceId, layerId, properties],
        {'belowLayerId': belowLayerId},
      ),
    );
  }

  @override
  Future<void> addHillshadeLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
  }) async {}

  @override
  Future<void> addHeatmapLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
  }) async {}

  @override
  Future<void> addSource(String sourceId, SourceProperties properties) async {
    calls.add(PlatformCall('addSource', [sourceId, properties]));
  }

  @override
  Future<void> setLayerVisibility(String layerId, bool visible) async {}

  @override
  Future<bool?> getLayerVisibility(String layerId) async => true;

  @override
  Future<Size> setWebMapToCustomSize(Size size) async => size;

  @override
  Future<void> waitUntilMapIsIdleAfterMovement() async {}

  @override
  Future<void> waitUntilMapTilesAreLoaded() async {}

  @override
  Future<Uint8List> takeSnapshot({int? width, int? height}) async =>
      Uint8List(0);

  @override
  Future<void> setStyle(String styleString) async {}
}
