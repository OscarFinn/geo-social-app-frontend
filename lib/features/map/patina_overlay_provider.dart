/// The settle-driven patina pipeline: on a camera settle, a far-cell change,
/// or the live style palette ([patinaStylePaletteProvider]) arriving,
/// fetches this viewport's basemap tiles, composes a [PatinaScene] off the
/// UI isolate (`Isolate.run`), paints and PNG-encodes it on the UI isolate,
/// and publishes a [PatinaOverlayFrame] for `map_screen` to register as a
/// MapLibre image source.
///
/// A settle only actually triggers a compose when it isn't already covered
/// by the last composed quad (see [PatinaOverlayNotifier.onCameraIdle]); at
/// most one compose runs at a time, and a trigger arriving while one is in
/// flight replaces any already-queued trigger rather than queuing a second
/// one (see [PatinaOverlayNotifier._trigger]).
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/engines/patina_render/patina_compose.dart';
import 'package:geo_social/core/engines/patina_render/patina_paint.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import './map_fetch_provider.dart';
import './patina_style_palette.dart';
import './patina_tiles.dart';

/// Toggles the whole pipeline. `false` clears any published frame — see
/// [PatinaOverlayNotifier.build].
class PatinaOverlayEnabledNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

final patinaOverlayEnabledProvider =
    NotifierProvider<PatinaOverlayEnabledNotifier, bool>(
      PatinaOverlayEnabledNotifier.new,
      name: 'patinaOverlayEnabled',
    );

/// The single [PatinaTileFetcher] (and so its LRU tile cache) shared across
/// every compose pass for the lifetime of the container.
final patinaTileFetcherProvider = Provider<PatinaTileFetcher>(
  (ref) => PatinaTileFetcher(),
  name: 'patinaTileFetcher',
);

/// One composed bitmap, ready for `addImageSource`/`updateImageSource`.
class PatinaOverlayFrame {
  const PatinaOverlayFrame({required this.pngBytes, required this.quad});

  final Uint8List pngBytes;
  final LatLngQuad quad;
}

/// Quad margin factor default: how much larger than the raw on-screen
/// viewport the composed quad is sized, per axis — the slack a pan or
/// zoom can move through before a settle actually needs a recompose (see
/// [PatinaOverlayNotifier._isCoveredByLastComposedQuad]).
const double kDefaultPatinaQuadMarginFactor = 1.3;

/// Settle-skip edge-guard default: the fraction of the composed quad's
/// margin given up as a safety band before its edge. A new settle's raw
/// viewport reaching into that band recomposes rather than risk showing
/// stale content right at the edge.
const double kDefaultPatinaQuadEdgeGuardFraction = 0.15;

/// Settle-skip zoom-delta default: a settle whose zoom has moved at least
/// this far from the last composed quad's zoom always recomposes, since the
/// quad's real-world ground span no longer matches what's on screen even if
/// the viewport is still spatially covered.
const double kDefaultPatinaZoomRecomposeDelta = 0.35;

/// Pitch span-factor cap default: bounds the `1/cos(tilt)` widening a
/// pitched camera adds to the quad — near-horizon tilts would otherwise
/// demand kilometres of compositing for a few compressed screen rows.
const double kDefaultPatinaPitchSpanFactorCap = 2.0;

/// Decode-cache bound default: how many tiles' decoded (mercator-fraction)
/// features [PatinaOverlayNotifier] keeps in its main-isolate LRU for the
/// next compose to reuse instead of re-decoding.
const int kDefaultPatinaMaxDecodedTiles = 64;

/// Compositor bitmap side length in px, matching the repaint spike's proven
/// size.
const double kDefaultPatinaBitmapSizePx = 2048.0;

/// Fixed MVT fetch zoom — MapTiler's planet tileset, not the camera's zoom.
const int kDefaultPatinaTileZoom = 14;

String _defaultApiKeyGetter() => dotenv.env['MAPTILER_API_KEY']!;

/// One remembered camera settle: the pose plus the on-screen viewport size
/// it was reported with, needed together to re-derive a quad.
typedef _Settle = ({
  CameraPosition pose,
  double viewportWidthPx,
  double viewportHeightPx,
});

/// A trigger accepted while a compose is already in flight — replaces any
/// previously queued trigger (latest wins) and runs once the in-flight one
/// finishes.
typedef _PendingTrigger = ({
  CameraPosition pose,
  List<FarCell> cells,
  double viewportWidthPx,
  double viewportHeightPx,
});

/// Drives [PatinaOverlayFrame] production. Every tunable is constructor-
/// settable with a production default so retuning breaks zero tests.
class PatinaOverlayNotifier extends Notifier<PatinaOverlayFrame?> {
  PatinaOverlayNotifier({
    this.quadMarginFactor = kDefaultPatinaQuadMarginFactor,
    this.quadEdgeGuardFraction = kDefaultPatinaQuadEdgeGuardFraction,
    this.zoomRecomposeDelta = kDefaultPatinaZoomRecomposeDelta,
    this.pitchSpanFactorCap = kDefaultPatinaPitchSpanFactorCap,
    this.maxDecodedTiles = kDefaultPatinaMaxDecodedTiles,
    this.bitmapSizePx = kDefaultPatinaBitmapSizePx,
    this.tileZoom = kDefaultPatinaTileZoom,
    this.transform = const PatinaTransform(),
    this.roadWidths = const RoadWidthTable(),
    String Function()? apiKeyGetter,
  }) : apiKeyGetter = apiKeyGetter ?? _defaultApiKeyGetter;

  final double quadMarginFactor;
  final double quadEdgeGuardFraction;
  final double zoomRecomposeDelta;
  final double pitchSpanFactorCap;
  final int maxDecodedTiles;
  final double bitmapSizePx;
  final int tileZoom;
  final PatinaTransform transform;

  /// Every classified feature class's own original sRGB colour — the live
  /// style's own loaded palette ([patinaStylePaletteProvider]) once it
  /// resolves, [kDefaultBaseColors] while it's loading or if it errors (see
  /// [build]).
  Map<String, ui.Color> originals = kDefaultBaseColors;

  /// The reference hue [transform] blends every class's target hue
  /// against — [originals]' own `background` hue, recomputed alongside it
  /// in [build].
  double referenceHueDeg = srgbToOklch(kDefaultBaseColors['background']!).h;

  /// The last [originals] applied, so [build] can tell "the palette
  /// provider actually resolved to something new" apart from "this build
  /// ran for an unrelated reason" (mirrors [_lastFar]'s own role for the
  /// far-cell check).
  Map<String, ui.Color>? _lastAppliedOriginals;

  final RoadWidthTable roadWidths;
  final String Function() apiKeyGetter;

  _Settle? _lastSettle;
  List<FarCell>? _lastFar;
  PatinaOverlayFrame? _lastFrame;

  /// Cancellation is a generation counter, not a token: disabling mid-flight
  /// bumps this, and the in-flight run notices at its next checkpoint and
  /// drops its result silently rather than publishing over a fresher one.
  /// Supersession by a newer settle no longer goes through this — see
  /// [_trigger] — because superseded work never starts in the first place.
  int _generation = 0;

  bool _busy = false;
  _PendingTrigger? _pendingTrigger;
  Completer<void>? _idle;
  bool _disposed = false;

  /// The lat/lng box + zoom of the quad currently (or about to be) covered,
  /// so the next settle can decide whether it's still inside it. Cleared on
  /// disable — see [build].
  _PoseQuad? _lastComposedQuad;
  double? _lastComposedZoom;

  /// Main-isolate decode cache: mercator-fraction features already decoded
  /// for a given tile, reused by the next compose that needs that tile
  /// instead of re-running MVT decode. Insertion order doubles as recency
  /// order — mirrors `PatinaTileFetcher._cache`'s own LRU.
  final Map<TileKey, ClassifiedTileFeatures> _decodedTileCache = {};

  @override
  PatinaOverlayFrame? build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);

    final enabled = ref.watch(patinaOverlayEnabledProvider);
    final far = ref.watch(mapDataProvider.select((s) => s.far));

    if (!enabled) {
      _generation++; // invalidates any run left over from before disabling
      // _lastSettle deliberately survives: map_screen forwards settles even
      // while disabled, so enabling composes immediately from the remembered
      // settle instead of waiting for the user to move the camera again.
      _lastFar = null;
      _lastFrame = null;
      _lastComposedQuad = null;
      _lastComposedZoom = null;
      _pendingTrigger = null;
      return null;
    }

    // Only watched once enabled: this is the fetch trigger for
    // patinaStylePaletteProvider's one-shot session fetch, and the pipeline
    // has no use for it (and no business making a real network call) while
    // the feature is off.
    final paletteAsync = ref.watch(patinaStylePaletteProvider);

    final farChanged = !identical(far, _lastFar);
    _lastFar = far;

    // kDefaultBaseColors while the fetch is loading or failed — fetch
    // failure already resolves to that same map inside patinaStylePalette-
    // Provider itself, so `orElse` only ever fires for the loading case.
    final resolvedOriginals = paletteAsync.maybeWhen(
      data: (palette) => palette,
      orElse: () => kDefaultBaseColors,
    );
    final paletteChanged = !identical(resolvedOriginals, _lastAppliedOriginals);
    if (paletteChanged) {
      _lastAppliedOriginals = resolvedOriginals;
      originals = resolvedOriginals;
      referenceHueDeg = srgbToOklch(resolvedOriginals['background']!).h;
    }

    if (farChanged || paletteChanged) {
      final settle = _lastSettle;
      // A far-cell change or a palette arrival always recomposes, bypassing
      // the settle-skip check entirely — the viewport hasn't moved, but
      // either what's claimed under it or the colours it repaints with has.
      if (settle != null) {
        _rememberComposedQuad(
          settle.pose,
          settle.viewportWidthPx,
          settle.viewportHeightPx,
        );
        _trigger(
          settle.pose,
          far,
          settle.viewportWidthPx,
          settle.viewportHeightPx,
        );
      }
    }

    return _lastFrame;
  }

  /// The settle entry `map_screen` calls once the camera comes to rest,
  /// with the real on-screen viewport size the quad sizes against. No-ops
  /// while disabled; skips the recompose entirely when [pose]'s viewport
  /// still sits comfortably inside the last composed quad (see
  /// [_isCoveredByLastComposedQuad]).
  void onCameraIdle(
    CameraPosition pose, {
    required double viewportWidthPx,
    required double viewportHeightPx,
  }) {
    _lastSettle = (
      pose: pose,
      viewportWidthPx: viewportWidthPx,
      viewportHeightPx: viewportHeightPx,
    );
    if (!ref.read(patinaOverlayEnabledProvider)) return;
    if (_isCoveredByLastComposedQuad(pose, viewportWidthPx, viewportHeightPx)) {
      return;
    }
    _rememberComposedQuad(pose, viewportWidthPx, viewportHeightPx);
    _trigger(
      pose,
      ref.read(mapDataProvider).far,
      viewportWidthPx,
      viewportHeightPx,
    );
  }

  /// Completes once no compose pass is in flight or queued — lets a test
  /// await a definitive settle instead of a fixed delay.
  Future<void> whenIdle() {
    if (!_busy) return Future.value();
    return (_idle ??= Completer<void>()).future;
  }

  void _rememberComposedQuad(
    CameraPosition pose,
    double viewportWidthPx,
    double viewportHeightPx,
  ) {
    _lastComposedQuad = _quadForPose(
      pose,
      viewportWidthPx: viewportWidthPx,
      viewportHeightPx: viewportHeightPx,
      quadMarginFactor: quadMarginFactor,
      pitchSpanFactorCap: pitchSpanFactorCap,
    );
    _lastComposedZoom = pose.zoom;
  }

  /// True when [pose]'s own raw viewport (no margin — this is what's
  /// actually on screen) fits inside the last composed quad shrunk by
  /// [quadEdgeGuardFraction], and the zoom hasn't moved past
  /// [zoomRecomposeDelta]. Both conditions use the same mercator-fraction
  /// math [_quadForPose] uses to size a compose quad in the first place.
  bool _isCoveredByLastComposedQuad(
    CameraPosition pose,
    double viewportWidthPx,
    double viewportHeightPx,
  ) {
    final lastQuad = _lastComposedQuad;
    final lastZoom = _lastComposedZoom;
    if (lastQuad == null || lastZoom == null) return false;
    if ((pose.zoom - lastZoom).abs() >= zoomRecomposeDelta) return false;

    final viewportRect = _mercatorRectFor(
      _quadForPose(
        pose,
        viewportWidthPx: viewportWidthPx,
        viewportHeightPx: viewportHeightPx,
        quadMarginFactor: 1.0, // no margin: the actual on-screen extent
        pitchSpanFactorCap: pitchSpanFactorCap,
      ),
    );
    final guard = _shrinkMercatorRect(
      _mercatorRectFor(lastQuad),
      quadEdgeGuardFraction,
    );
    return _mercatorRectContains(guard, viewportRect);
  }

  /// Accepts a trigger to compose [pose]/[cells]/viewport. At most one
  /// compose runs at a time: a trigger arriving while one is in flight
  /// replaces any already-queued trigger (latest wins) rather than queuing
  /// a second one, and runs once the in-flight one finishes.
  void _trigger(
    CameraPosition pose,
    List<FarCell> cells,
    double viewportWidthPx,
    double viewportHeightPx,
  ) {
    if (_busy) {
      _pendingTrigger = (
        pose: pose,
        cells: cells,
        viewportWidthPx: viewportWidthPx,
        viewportHeightPx: viewportHeightPx,
      );
      return;
    }
    _busy = true;
    unawaited(_runComposeQueue(pose, cells, viewportWidthPx, viewportHeightPx));
  }

  Future<void> _runComposeQueue(
    CameraPosition pose,
    List<FarCell> cells,
    double viewportWidthPx,
    double viewportHeightPx,
  ) async {
    var next = (
      pose: pose,
      cells: cells,
      viewportWidthPx: viewportWidthPx,
      viewportHeightPx: viewportHeightPx,
    );
    while (true) {
      await _runCompose(
        next.pose,
        next.cells,
        next.viewportWidthPx,
        next.viewportHeightPx,
      );
      final pending = _pendingTrigger;
      if (pending == null) break;
      _pendingTrigger = null;
      next = pending;
    }
    _busy = false;
    final idle = _idle;
    _idle = null;
    idle?.complete();
  }

  Future<void> _runCompose(
    CameraPosition pose,
    List<FarCell> cells,
    double viewportWidthPx,
    double viewportHeightPx,
  ) async {
    final myGeneration = ++_generation;
    try {
      final quad = _quadForPose(
        pose,
        viewportWidthPx: viewportWidthPx,
        viewportHeightPx: viewportHeightPx,
        quadMarginFactor: quadMarginFactor,
        pitchSpanFactorCap: pitchSpanFactorCap,
      );
      final box = MercatorBox.forLatLngBox(
        minLat: quad.minLat,
        maxLat: quad.maxLat,
        minLng: quad.minLng,
        maxLng: quad.maxLng,
        bitmapSizePx: bitmapSizePx,
      );
      final tiles = tilesForBox(
        minLat: quad.minLat,
        maxLat: quad.maxLat,
        minLng: quad.minLng,
        maxLng: quad.maxLng,
        tileZoom: tileZoom,
      );

      final apiKey = apiKeyGetter();
      final fetcher = ref.read(patinaTileFetcherProvider);

      final composeTiles = <PatinaComposeTile>[];
      final tilesToFetch = <({int x, int y})>[];
      for (final t in tiles) {
        final key = (tileX: t.x, tileY: t.y);
        final cached = _decodedTileCache.remove(key);
        if (cached != null) {
          _decodedTileCache[key] = cached; // reinsert bumps recency on hit
          composeTiles.add(
            PatinaComposeTile.decoded(tileX: t.x, tileY: t.y, decoded: cached),
          );
        } else {
          tilesToFetch.add(t);
        }
      }

      final fetchWatch = Stopwatch()..start();
      final fetchedBytes = await Future.wait([
        for (final t in tilesToFetch)
          fetcher.tileBytes(tileZoom, t.x, t.y, apiKey: apiKey),
      ]);
      fetchWatch.stop();
      if (_generation != myGeneration) return;

      for (var i = 0; i < tilesToFetch.length; i++) {
        composeTiles.add(
          PatinaComposeTile.raw(
            tileX: tilesToFetch[i].x,
            tileY: tilesToFetch[i].y,
            bytes: fetchedBytes[i],
          ),
        );
      }

      final input = PatinaComposeInput(
        tiles: composeTiles,
        tileZoom: tileZoom,
        cells: cells,
        box: box,
        transform: transform,
        originals: originals,
        referenceHueDeg: referenceHueDeg,
        settledZoom: pose.zoom,
        roadWidths: roadWidths,
      );

      final sceneWatch = Stopwatch()..start();
      final output = await Isolate.run(() => composePatinaScene(input));
      sceneWatch.stop();
      if (_generation != myGeneration) return;

      _rememberDecodedTiles(output.decodedTiles);
      final scene = output.scene;

      final paintWatch = Stopwatch()..start();
      final picture = paintPatinaScene(scene, bitmapSizePx: bitmapSizePx);
      paintWatch.stop();

      final encodeWatch = Stopwatch()..start();
      final image = await picture.toImage(
        bitmapSizePx.toInt(),
        bitmapSizePx.toInt(),
      );
      final Uint8List pngBytes;
      try {
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        if (byteData == null) {
          throw StateError('PatinaOverlay: PNG encode returned null.');
        }
        pngBytes = byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        );
      } finally {
        image.dispose();
      }
      encodeWatch.stop();

      debugPrint(
        '[PATINA] tiles=${tiles.length} '
        'decodedTiles=${output.decodedTiles.length}/${tiles.length} '
        'fetch=${fetchWatch.elapsedMilliseconds}ms '
        'scene=${sceneWatch.elapsedMilliseconds}ms '
        'paint=${paintWatch.elapsedMilliseconds}ms '
        'encode=${encodeWatch.elapsedMilliseconds}ms',
      );

      if (_disposed || _generation != myGeneration) return;
      final frame = PatinaOverlayFrame(
        pngBytes: pngBytes,
        quad: _toLatLngQuad(quad),
      );
      _lastFrame = frame;
      state = frame;
    } catch (e, st) {
      // Coverage was claimed at trigger-acceptance; a failed compose must
      // surrender it or every later settle inside this quad skips against a
      // frame that never rendered.
      _lastComposedQuad = null;
      _lastComposedZoom = null;
      faultLog.report(e, st, context: 'patinaOverlay');
      debugPrint('[PATINA] frame failed: $e');
    }
  }

  void _rememberDecodedTiles(
    Map<TileKey, ClassifiedTileFeatures> newlyDecoded,
  ) {
    for (final entry in newlyDecoded.entries) {
      _decodedTileCache.remove(entry.key);
      _decodedTileCache[entry.key] = entry.value;
      if (_decodedTileCache.length > maxDecodedTiles) {
        _decodedTileCache.remove(_decodedTileCache.keys.first);
      }
    }
  }
}

final patinaOverlayProvider =
    NotifierProvider<PatinaOverlayNotifier, PatinaOverlayFrame?>(
      PatinaOverlayNotifier.new,
      name: 'patinaOverlay',
    );

typedef _PoseQuad = ({
  double minLat,
  double maxLat,
  double minLng,
  double maxLng,
});

/// An axis-aligned lat/lng box around [pose]'s target, sized off the real
/// on-screen viewport: half-span per axis is (the larger viewport
/// dimension / 2) * [quadMarginFactor] * metres-per-logical-px at [pose]'s
/// zoom/latitude, using the 512px-tile mercator constant (the correct
/// style-pixel conversion — see `mercator_grid.dart`).
///
/// The quad stays square even for a non-square viewport: the compositor
/// bitmap itself is a fixed square, so sizing off the larger dimension
/// guarantees neither axis is cropped once that square bitmap is stretched
/// back over the real viewport.
_PoseQuad _quadForPose(
  CameraPosition pose, {
  required double viewportWidthPx,
  required double viewportHeightPx,
  required double quadMarginFactor,
  required double pitchSpanFactorCap,
}) {
  final lat = pose.target.latitude;
  final lng = pose.target.longitude;

  final viewportDimensionPx = max(viewportWidthPx, viewportHeightPx);
  final metresPerLogicalPx =
      kMetresPerPixelEquatorZoom0Tile512 *
      cos(lat * pi / 180) /
      pow(2, pose.zoom);
  // A pitched camera sees more ground rows than a flat one; 1/cos(tilt) is
  // the first-order correction, capped because near-horizon tilts see
  // kilometres of ground that compress into a few screen rows — not worth
  // compositing.
  final pitchFactor = min(1 / cos(pose.tilt * pi / 180), pitchSpanFactorCap);
  final halfSpanMetres =
      viewportDimensionPx /
      2 *
      quadMarginFactor *
      pitchFactor *
      metresPerLogicalPx;

  final dLatDeg = halfSpanMetres / kEarthRadiusMetres * 180 / pi;
  final dLngDeg =
      halfSpanMetres / (kEarthRadiusMetres * cos(lat * pi / 180)) * 180 / pi;

  return (
    minLat: lat - dLatDeg,
    maxLat: lat + dLatDeg,
    minLng: lng - dLngDeg,
    maxLng: lng + dLngDeg,
  );
}

typedef _MercatorRect = ({
  double mxMin,
  double mxMax,
  double myMin,
  double myMax,
});

_MercatorRect _mercatorRectFor(_PoseQuad quad) => (
  mxMin: mercatorXFraction(quad.minLng),
  mxMax: mercatorXFraction(quad.maxLng),
  myMin: mercatorYFraction(quad.maxLat), // north = smaller mercator y
  myMax: mercatorYFraction(quad.minLat),
);

_MercatorRect _shrinkMercatorRect(_MercatorRect r, double guardFraction) {
  final halfX = (r.mxMax - r.mxMin) / 2 * (1 - guardFraction);
  final halfY = (r.myMax - r.myMin) / 2 * (1 - guardFraction);
  final cx = (r.mxMax + r.mxMin) / 2;
  final cy = (r.myMax + r.myMin) / 2;
  return (
    mxMin: cx - halfX,
    mxMax: cx + halfX,
    myMin: cy - halfY,
    myMax: cy + halfY,
  );
}

bool _mercatorRectContains(_MercatorRect outer, _MercatorRect inner) =>
    inner.mxMin >= outer.mxMin &&
    inner.mxMax <= outer.mxMax &&
    inner.myMin >= outer.myMin &&
    inner.myMax <= outer.myMax;

/// Corner order fixed by the plugin's [LatLngQuad]: topLeft, topRight,
/// bottomRight, bottomLeft (clockwise from the north-west corner).
LatLngQuad _toLatLngQuad(_PoseQuad quad) => LatLngQuad(
  topLeft: LatLng(quad.maxLat, quad.minLng),
  topRight: LatLng(quad.maxLat, quad.maxLng),
  bottomRight: LatLng(quad.minLat, quad.maxLng),
  bottomLeft: LatLng(quad.minLat, quad.minLng),
);
