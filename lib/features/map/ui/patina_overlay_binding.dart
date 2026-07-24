/// Drives the patina overlay's entire map-controller side: captures each
/// settle's screen-corner/ground pairs and forwards them into
/// [patinaOverlayProvider], then applies every published [PatinaTileFrame]
/// snapshot to the controller — image sources/raster layers, plus the debug
/// tile-border overlay when [kPatinaDebugTileBorders] is on. `map_screen`
/// owns the controller and the map lifecycle callbacks; it hands both to
/// this binding at each call rather than the binding keeping one of its own.
library;

import 'dart:async';
import 'dart:math';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import '../patina_overlay_provider.dart';

/// Debug overlay: tints, outlines, and labels every published patina tile's
/// ground bounds by its grid zoom, so LoD tile placement can be checked
/// against the live camera on device. Throwaway — flip off (and remove)
/// once the placement pass is done.
const bool kPatinaDebugTileBorders = false;

const _patinaDebugBordersSource = 'patina-debug-borders-source';
const _patinaDebugBordersFillLayer = 'patina-debug-borders-fill-layer';
const _patinaDebugBordersLineLayer = 'patina-debug-borders-line-layer';
const _patinaDebugBordersLabelLayer = 'patina-debug-borders-label-layer';

/// The raster layer id for compose tile source [sourceId] — one layer per
/// tile source, mirroring `patinaTileSourceId`'s own per-tile key.
String _patinaTileLayerId(String sourceId) => '$sourceId-layer';

/// Owns the patina pipeline's map-controller wiring. Constructed once per
/// map session; every method takes the live [MapLibreMapController]
/// explicitly, so this binding never risks acting on a stale one.
class PatinaOverlayBinding {
  PatinaOverlayBinding({required this.readNotifier});

  /// Reads the live [patinaOverlayProvider] notifier — a closure rather than
  /// a captured instance, so a settle always forwards to whichever notifier
  /// the provider currently holds.
  final PatinaOverlayNotifier Function() readNotifier;

  // Debug-only (kPatinaDebugTileBorders): the latest settle's corner pairs
  // and devicePixelRatio, retained so the tile-border overlay can compute
  // each visible tile's own delivered resolution without a fresh toLatLng
  // round-trip.
  List<CornerPair>? _debugCornerPairs;
  double _debugDevicePixelRatio = 1.0;

  /// Style-load init for the patina-only layers: the debug tile-border
  /// source, when [kPatinaDebugTileBorders] is on (a no-op otherwise).
  /// Added last, with no belowLayerId, so the initial paint order puts it on
  /// top — [onPublishedFramesChanged] reclaims the top of the stack on every
  /// later refresh regardless of what else lands there.
  Future<void> onStyleLoaded(MapLibreMapController controller) async {
    if (!kPatinaDebugTileBorders) return;
    const empty = <String, dynamic>{
      'type': 'FeatureCollection',
      'features': <Map<String, dynamic>>[],
    };
    await controller.addGeoJsonSource(_patinaDebugBordersSource, empty);
    await _addPatinaDebugBorderLayers(controller);
  }

  /// The settle's four screen-corner/ground pairs [patinaOverlayProvider]
  /// fits its view quad from: real `toLatLng` unprojections of the
  /// [viewportSize] corners when the plugin answers, otherwise [region]'s
  /// own corners (coarser axis-aligned coverage, never worse). A
  /// debug-only check compares the two against each other — the plugin's
  /// own [region] is itself the bbox of these same corners, so a
  /// disagreement beyond rounding means the screen points hit a different
  /// pixel space (logical vs device) than the native side assumed.
  Future<List<CornerPair>> capturePatinaCornerPairs(
    MapLibreMapController controller,
    LatLngBounds region,
    Size viewportSize,
    double devicePixelRatio,
  ) async {
    final w = viewportSize.width;
    final h = viewportSize.height;
    final screenPoints = [
      Point(0.0, 0.0),
      Point(w, 0.0),
      Point(0.0, h),
      Point(w, h),
    ];
    // The Android plugin's toLatLng takes device pixels where iOS takes
    // logical points — the span assert below trips at a ratio of exactly
    // devicePixelRatio when the wrong space is used. Only the native query
    // scales: the pair's screen side stays logical, so the fitted mapping
    // and every extent measured through it read in logical px on both
    // platforms.
    final queryScale = defaultTargetPlatform == TargetPlatform.android
        ? devicePixelRatio
        : 1.0;

    List<CornerPair>? pairs;
    try {
      final corners = await Future.wait([
        for (final p in screenPoints)
          controller.toLatLng(Point(p.x * queryScale, p.y * queryScale)),
      ]);
      pairs = [
        for (var i = 0; i < screenPoints.length; i++)
          (
            ground: (
              mx: mercatorXFraction(corners[i].longitude),
              my: mercatorYFraction(corners[i].latitude),
            ),
            screen: (sx: screenPoints[i].x, sy: screenPoints[i].y),
          ),
      ];
    } catch (_) {
      pairs = null;
    }
    pairs ??= _fallbackPatinaCornerPairs(region, w, h);

    final groundCorners = [for (final p in pairs) p.ground];
    final cornerMxSpan =
        groundCorners.map((g) => g.mx).reduce(max) -
        groundCorners.map((g) => g.mx).reduce(min);
    final cornerMySpan =
        groundCorners.map((g) => g.my).reduce(max) -
        groundCorners.map((g) => g.my).reduce(min);
    final regionMxSpan =
        mercatorXFraction(region.northeast.longitude) -
        mercatorXFraction(region.southwest.longitude);
    final regionMySpan =
        mercatorYFraction(region.southwest.latitude) -
        mercatorYFraction(region.northeast.latitude);
    final mismatch =
        (regionMxSpan > 0 &&
            (cornerMxSpan - regionMxSpan).abs() / regionMxSpan > 0.2) ||
        (regionMySpan > 0 &&
            (cornerMySpan - regionMySpan).abs() / regionMySpan > 0.2);
    if (mismatch) {
      assert(
        false,
        'patina corner span ($cornerMxSpan x $cornerMySpan) disagrees with '
        'getVisibleRegion span ($regionMxSpan x $regionMySpan) by more than '
        '20% — the screen points passed to toLatLng are likely in a '
        'different pixel space (logical vs device) than getVisibleRegion '
        'assumes.',
      );
    }

    return pairs;
  }

  /// [region]'s own corners as corner pairs — axis-aligned coverage from
  /// the region alone, used when the corner query's `toLatLng` unprojection
  /// fails.
  List<CornerPair> _fallbackPatinaCornerPairs(
    LatLngBounds region,
    double w,
    double h,
  ) {
    final minLat = region.southwest.latitude;
    final maxLat = region.northeast.latitude;
    final minLng = region.southwest.longitude;
    final maxLng = region.northeast.longitude;
    return [
      (
        ground: (mx: mercatorXFraction(minLng), my: mercatorYFraction(maxLat)),
        screen: (sx: 0.0, sy: 0.0),
      ),
      (
        ground: (mx: mercatorXFraction(maxLng), my: mercatorYFraction(maxLat)),
        screen: (sx: w, sy: 0.0),
      ),
      (
        ground: (mx: mercatorXFraction(minLng), my: mercatorYFraction(minLat)),
        screen: (sx: 0.0, sy: h),
      ),
      (
        ground: (mx: mercatorXFraction(maxLng), my: mercatorYFraction(minLat)),
        screen: (sx: w, sy: h),
      ),
    ];
  }

  /// Forwards one settle into [patinaOverlayProvider], remembering [pairs]
  /// and [devicePixelRatio] for the debug tile-border overlay when
  /// [kPatinaDebugTileBorders] is on.
  void forwardSettle(
    CameraPosition pose,
    List<CornerPair> pairs,
    double devicePixelRatio,
  ) {
    if (kPatinaDebugTileBorders) {
      _debugCornerPairs = pairs;
      _debugDevicePixelRatio = devicePixelRatio;
    }
    readNotifier().onCameraIdle(
      pose,
      pairs,
      devicePixelRatio: devicePixelRatio,
    );
  }

  /// Applies one [patinaOverlayProvider] publish against [controller]: diffs
  /// [previous] against [next] to drive the image-source/raster-layer
  /// lifecycle, then refreshes the debug tile-border overlay when
  /// [kPatinaDebugTileBorders] is on.
  void onPublishedFramesChanged(
    MapLibreMapController controller,
    Map<String, PatinaTileFrame> previous,
    Map<String, PatinaTileFrame> next,
  ) {
    unawaited(_applyPatinaDiff(controller, previous, next));
    if (kPatinaDebugTileBorders) {
      unawaited(_applyPatinaDebugBorders(controller, next));
    }
  }

  /// Diffs consecutive [patinaOverlayProvider] snapshots and applies exactly
  /// the change: a new key adds a source+layer, a same key at a newer
  /// [PatinaTileFrame.version] updates the source in place, a removed key
  /// tears both down. One aggregate upload-span print per diff, mirroring
  /// the spike's per-frame timing.
  Future<void> _applyPatinaDiff(
    MapLibreMapController controller,
    Map<String, PatinaTileFrame> previous,
    Map<String, PatinaTileFrame> next,
  ) async {
    final adds = <PatinaTileFrame>[];
    final updates = <PatinaTileFrame>[];
    final removes = <String>[];

    for (final entry in next.entries) {
      final prevFrame = previous[entry.key];
      if (prevFrame == null) {
        adds.add(entry.value);
      } else if (prevFrame.version != entry.value.version) {
        updates.add(entry.value);
      }
    }
    for (final sourceId in previous.keys) {
      if (!next.containsKey(sourceId)) removes.add(sourceId);
    }
    if (adds.isEmpty && updates.isEmpty && removes.isEmpty) return;

    final uploadWatch = Stopwatch()..start();
    for (final frame in adds) {
      await _addPatinaTileLayer(controller, frame);
    }
    for (final frame in updates) {
      await _updatePatinaTileLayer(controller, frame);
    }
    for (final sourceId in removes) {
      await _removePatinaTileLayer(controller, sourceId);
    }
    uploadWatch.stop();
    debugPrint(
      '[PATINA] upload=${uploadWatch.elapsedMilliseconds}ms '
      '(${adds.length} adds, ${updates.length} updates, '
      '${removes.length} removes)',
    );
  }

  /// Debug-only ([kPatinaDebugTileBorders]): rebuilds the tile-border layers
  /// and their FeatureCollection from [snapshot] — one polygon per
  /// currently-published tile, ringed from its own [PatinaTileFrame.quad]
  /// corners, tagged with its grid zoom for the fill/line colours to key off
  /// and its delivered resolution (see [_patinaDebugResolutionLabel]) for
  /// the label. The three layers are torn down and rebuilt with no
  /// belowLayerId on every call: layers added after style load (the patina
  /// image layers among them) can land above them otherwise, and this is
  /// the only way to reclaim the top of the stack.
  Future<void> _applyPatinaDebugBorders(
    MapLibreMapController controller,
    Map<String, PatinaTileFrame> snapshot,
  ) async {
    for (final layerId in [
      _patinaDebugBordersFillLayer,
      _patinaDebugBordersLineLayer,
      _patinaDebugBordersLabelLayer,
    ]) {
      try {
        await controller.removeLayer(layerId);
      } catch (_) {
        // Nothing to remove yet — expected on the very first call.
      }
    }
    await _addPatinaDebugBorderLayers(controller);

    try {
      final pairs = _debugCornerPairs;
      final fit = pairs == null ? null : GroundToScreen.fromPairs(pairs);
      // Same TL/TR/BL/BR -> perimeter reorder patinaNeededSetForPose applies
      // to cornerPairs before handing them to clipTileToQuad.
      final quad = pairs == null
          ? null
          : [
              pairs[0].ground,
              pairs[1].ground,
              pairs[3].ground,
              pairs[2].ground,
            ];

      final features = [
        for (final frame in snapshot.values)
          {
            'type': 'Feature',
            'properties': {
              'zc': frame.key.zc,
              'res': _patinaDebugResolutionLabel(
                frame.key,
                fit: fit,
                quad: quad,
                devicePixelRatio: _debugDevicePixelRatio,
              ),
            },
            'geometry': {
              'type': 'Polygon',
              'coordinates': [
                [
                  [frame.quad.topLeft.longitude, frame.quad.topLeft.latitude],
                  [frame.quad.topRight.longitude, frame.quad.topRight.latitude],
                  [
                    frame.quad.bottomRight.longitude,
                    frame.quad.bottomRight.latitude,
                  ],
                  [
                    frame.quad.bottomLeft.longitude,
                    frame.quad.bottomLeft.latitude,
                  ],
                  [frame.quad.topLeft.longitude, frame.quad.topLeft.latitude],
                ],
              ],
            },
          },
      ];
      await controller.setGeoJsonSource(_patinaDebugBordersSource, {
        'type': 'FeatureCollection',
        'features': features,
      });
    } catch (e, st) {
      debugPrint('[PATINA] debug borders update failed: $e\n$st');
    }
  }

  /// The tile-border overlay's three layers, keyed off
  /// [_patinaDebugBordersSource]'s `zc` property: a fill for the primary
  /// whole-tile tint, a line for the outline, a symbol for the zoom label.
  /// Each is added independently so one throwing (e.g. a malformed match
  /// expression) doesn't block the other two, and its own error prints
  /// verbatim — the one signal available for a styling fault that would
  /// otherwise just show as "nothing appeared".
  Future<void> _addPatinaDebugBorderLayers(
    MapLibreMapController controller,
  ) async {
    final zcColorMatch = [
      Expressions.match,
      [Expressions.get, 'zc'],
      12,
      '#ff2d55',
      13,
      '#ff3b30',
      14,
      '#ff9500',
      15,
      '#ffcc00',
      16,
      '#34c759',
      17,
      '#5ac8fa',
      18,
      '#af52de',
      '#ffffff',
    ];
    try {
      await controller.addFillLayer(
        _patinaDebugBordersSource,
        _patinaDebugBordersFillLayer,
        FillLayerProperties(fillColor: zcColorMatch, fillOpacity: 0.18),
        enableInteraction: false,
      );
    } catch (e) {
      debugPrint('[PATINA] debug fill layer failed: $e');
    }
    try {
      await controller.addLineLayer(
        _patinaDebugBordersSource,
        _patinaDebugBordersLineLayer,
        LineLayerProperties(
          lineColor: zcColorMatch,
          lineWidth: 5.0,
          lineOpacity: 0.9,
        ),
        enableInteraction: false,
      );
    } catch (e) {
      debugPrint('[PATINA] debug line layer failed: $e');
    }
    try {
      await controller.addSymbolLayer(
        _patinaDebugBordersSource,
        _patinaDebugBordersLabelLayer,
        const SymbolLayerProperties(
          textField: '{res}',
          textSize: 26,
          textColor: '#ffffff',
          textHaloColor: '#000000',
          textHaloWidth: 2.5,
          textAllowOverlap: true,
        ),
        enableInteraction: false,
      );
    } catch (e) {
      debugPrint('[PATINA] debug label layer failed: $e');
    }
  }

  /// The tile-border overlay's label for [key]'s tile: its delivered
  /// resolution at the densest visible point, as bitmap texels per PHYSICAL
  /// screen pixel (`'2.4x'` oversampled and sharp, `'0.6x'` under-resolved
  /// and soft), formatted to one decimal with a trailing `x`. `'off'` when
  /// [fit] or [quad] is unavailable (no settle retained yet) or the tile has
  /// no visible overlap with [quad] — a published tile can outlive the
  /// settle that produced it while its replacement composes (see
  /// `_pruneUnneededPublishedTiles`).
  ///
  /// Mirrors `lodTileCover`'s own split measure exactly (same finite
  /// difference, same eps) so the label reads as the true input to that
  /// decision rather than an approximation of it.
  String _patinaDebugResolutionLabel(
    PatinaTileKey key, {
    required GroundToScreen? fit,
    required List<GroundPoint>? quad,
    required double devicePixelRatio,
  }) {
    if (fit == null || quad == null) return 'off';
    final clipped = clipTileToQuad(key.zc, key.x, key.y, quad);
    if (clipped.length < 3) return 'off';

    final tileSize = 1.0 / (1 << key.zc);
    final eps = tileSize * 1e-3;
    var maxDensity = 0.0;
    for (final point in clipped) {
      final base = fit.project(point.mx, point.my);
      final steppedX = fit.project(point.mx + eps, point.my);
      final steppedY = fit.project(point.mx, point.my + eps);
      final densityX =
          sqrt(
            (steppedX.sx - base.sx) * (steppedX.sx - base.sx) +
                (steppedX.sy - base.sy) * (steppedX.sy - base.sy),
          ) /
          eps;
      final densityY =
          sqrt(
            (steppedY.sx - base.sx) * (steppedY.sx - base.sx) +
                (steppedY.sy - base.sy) * (steppedY.sy - base.sy),
          ) /
          eps;
      maxDensity = max(maxDensity, max(densityX, densityY));
    }

    final fullTilePhysicalExtentPx = tileSize * maxDensity * devicePixelRatio;
    final texelsPerPhysicalPx =
        kDefaultPatinaBitmapSizePx / fullTilePhysicalExtentPx;
    return '${texelsPerPhysicalPx.toStringAsFixed(1)}x';
  }

  Future<void> _addPatinaTileLayer(
    MapLibreMapController controller,
    PatinaTileFrame frame,
  ) async {
    try {
      await controller.addImageSource(
        frame.sourceId,
        frame.pngBytes,
        frame.quad,
      );
      await controller.addRasterLayer(
        frame.sourceId,
        _patinaTileLayerId(frame.sourceId),
        const RasterLayerProperties(),
        belowLayerId: kFarLayer,
      );
    } catch (e, st) {
      debugPrint('[PATINA] add layer failed: $e\n$st');
    }
  }

  Future<void> _updatePatinaTileLayer(
    MapLibreMapController controller,
    PatinaTileFrame frame,
  ) async {
    try {
      await controller.updateImageSource(
        frame.sourceId,
        frame.pngBytes,
        frame.quad,
      );
    } catch (e, st) {
      debugPrint('[PATINA] update layer failed: $e\n$st');
    }
  }

  Future<void> _removePatinaTileLayer(
    MapLibreMapController controller,
    String sourceId,
  ) async {
    try {
      await controller.removeLayer(_patinaTileLayerId(sourceId));
      await controller.removeSource(sourceId);
    } catch (e, st) {
      debugPrint('[PATINA] remove layer failed: $e\n$st');
    }
  }
}
