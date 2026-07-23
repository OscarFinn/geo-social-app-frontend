/// The settle-driven patina pipeline: world-aligned compose tiles at a
/// camera-zoom-derived grid zoom ([patinaComposeZoomForCameraZoom]), each
/// composed independently and cached by tile key. On a camera settle, a
/// far-cell change, or the live style palette ([patinaStylePaletteProvider])
/// arriving, [PatinaOverlayNotifier] recomputes the needed tile set
/// ([patinaNeededSetForPose]: on-screen VISIBLE tiles plus a prefetch ring)
/// and schedules per-tile composes — visible before prefetch, serial (one
/// compose in flight at a time), a needed-set change reprioritising the
/// queue and dropping jobs that fell out of it (an already in-flight job
/// always finishes). Each tile's compose fetches its own basemap data
/// tile(s) via [PatinaTileFetcher], runs [composePatinaScene] under
/// `Isolate.run`, then paints/PNG-encodes on the UI isolate. The published
/// state is an immutable `Map<String, PatinaTileFrame>` keyed by
/// [patinaTileSourceId] — `map_screen` diffs consecutive snapshots to drive
/// `addImageSource`/`updateImageSource`/`removeLayer`+`removeSource`.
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

/// Toggles the whole pipeline. Defaults on — production ships the patina
/// overlay by default; `false` clears any published frame — see
/// [PatinaOverlayNotifier.build].
class PatinaOverlayEnabledNotifier extends Notifier<bool> {
  @override
  bool build() => true;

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

/// A compose tile's grid coordinate — the standard XYZ/quadtree scheme, so a
/// tile at [zc] bit-shifts exactly onto its parent/children at any other
/// zoom (see [PatinaOverlayNotifier._tilesCoveringOldTileAtNewZoom]).
typedef PatinaTileKey = ({int zc, int x, int y});

/// The MapLibre image-source id one compose tile publishes under.
String patinaTileSourceId(PatinaTileKey key) =>
    'patina-tile-${key.zc}-${key.x}-${key.y}';

/// One compose tile's result, ready for `addImageSource`/`updateImageSource`.
/// [version] is the [PatinaOverlayNotifier._contentVersion] this frame was
/// composed at, so a cache hit can tell "still current" apart from "stale,
/// needs recomposing" without re-running the compose.
class PatinaTileFrame {
  const PatinaTileFrame({
    required this.key,
    required this.pngBytes,
    required this.quad,
    required this.version,
  });

  final PatinaTileKey key;
  final Uint8List pngBytes;
  final LatLngQuad quad;
  final int version;

  String get sourceId => patinaTileSourceId(key);
}

/// Pitch span-factor cap default: bounds the `1/cos(tilt)` widening a
/// pitched camera adds to the on-screen region — near-horizon tilts would
/// otherwise demand kilometres of ground for a few compressed screen rows.
const double kDefaultPatinaPitchSpanFactorCap = 2.0;

/// Grid-zoom offset default: the compose grid zoom trails the floored
/// camera zoom by this much (see [patinaComposeZoomForCameraZoom]) — one
/// level coarser keeps a compose tile's on-screen texel density sharp
/// across the whole band it's clamped to before the next floor crossing.
const int kDefaultPatinaComposeZoomOffset = 1;

/// Compose grid zoom clamps — see [patinaComposeZoomForCameraZoom].
const int kDefaultPatinaMinComposeZoom = 13;
const int kDefaultPatinaMaxComposeZoom = 18;

/// Prefetch ring depth default: how many tiles deep around the on-screen
/// VISIBLE set get pre-composed (see [patinaNeededSetForPose]) so a small
/// pan or zoom finds its next tile already cached.
const int kDefaultPatinaRingDepth = 1;

/// Decode-cache bound default: how many *data* tiles (the fixed MVT fetch
/// zoom, not the compose grid zoom) [PatinaOverlayNotifier] keeps decoded in
/// its main-isolate LRU for the next compose needing that tile to reuse.
const int kDefaultPatinaMaxDecodedTiles = 64;

/// Compose-tile cache bound default: how many composed [PatinaTileFrame]s
/// stay resident (LRU) — comfortably covers one settled viewport's visible
/// tiles plus their prefetch ring across a few settles.
const int kDefaultPatinaMaxComposeTileCache = 32;

/// Compositor bitmap side length in px, per compose tile.
const double kDefaultPatinaBitmapSizePx = 2048.0;

/// Fixed MVT fetch zoom — MapTiler's planet tileset, not the compose grid
/// zoom. A compose tile at this zoom or finer sits inside exactly one data
/// tile; a coarser one spans several (see
/// [PatinaOverlayNotifier._dataTilesForComposeTile]).
const int kDefaultPatinaTileZoom = 14;

String _defaultApiKeyGetter() => dotenv.env['MAPTILER_API_KEY']!;

/// The compose grid zoom for a settled camera [cameraZoom]: one level
/// coarser than the floored zoom, clamped to [minComposeZoom]/
/// [maxComposeZoom]. Constant within a "band" (the span between consecutive
/// integer-zoom floors); crossing a floor changes it by one level.
int patinaComposeZoomForCameraZoom(
  double cameraZoom, {
  int composeZoomOffset = kDefaultPatinaComposeZoomOffset,
  int minComposeZoom = kDefaultPatinaMinComposeZoom,
  int maxComposeZoom = kDefaultPatinaMaxComposeZoom,
}) => (cameraZoom.floor() - composeZoomOffset).clamp(
  minComposeZoom,
  maxComposeZoom,
);

/// One settle's tile need at its derived compose grid zoom: every tile
/// intersecting the on-screen viewport ([visible]) plus the ring of tiles
/// [ringDepth] deep around it ([prefetch]) that primes neighbours ahead of
/// camera motion. [prefetch] excludes anything already in [visible] and any
/// tile outside the grid's own bounds at [composeZoom].
typedef PatinaNeededSet = ({
  int composeZoom,
  Set<PatinaTileKey> visible,
  Set<PatinaTileKey> prefetch,
});

/// The on-screen lat/lng box for [pose] at its real viewport size (no
/// margin — the prefetch ring is the margin now), widened for pitch by
/// `1/cos(tilt)` up to [pitchSpanFactorCap].
({double minLat, double maxLat, double minLng, double maxLng})
_onScreenViewportBounds(
  CameraPosition pose, {
  required double viewportWidthPx,
  required double viewportHeightPx,
  required double pitchSpanFactorCap,
}) {
  final lat = pose.target.latitude;
  final lng = pose.target.longitude;

  final viewportDimensionPx = max(viewportWidthPx, viewportHeightPx);
  final metresPerLogicalPx =
      kMetresPerPixelEquatorZoom0Tile512 *
      cos(lat * pi / 180) /
      pow(2, pose.zoom);
  final pitchFactor = min(1 / cos(pose.tilt * pi / 180), pitchSpanFactorCap);
  final halfSpanMetres =
      viewportDimensionPx / 2 * pitchFactor * metresPerLogicalPx;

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

PatinaNeededSet patinaNeededSetForPose(
  CameraPosition pose, {
  required double viewportWidthPx,
  required double viewportHeightPx,
  double pitchSpanFactorCap = kDefaultPatinaPitchSpanFactorCap,
  int composeZoomOffset = kDefaultPatinaComposeZoomOffset,
  int minComposeZoom = kDefaultPatinaMinComposeZoom,
  int maxComposeZoom = kDefaultPatinaMaxComposeZoom,
  int ringDepth = kDefaultPatinaRingDepth,
}) {
  final zc = patinaComposeZoomForCameraZoom(
    pose.zoom,
    composeZoomOffset: composeZoomOffset,
    minComposeZoom: minComposeZoom,
    maxComposeZoom: maxComposeZoom,
  );
  final bounds = _onScreenViewportBounds(
    pose,
    viewportWidthPx: viewportWidthPx,
    viewportHeightPx: viewportHeightPx,
    pitchSpanFactorCap: pitchSpanFactorCap,
  );
  final visibleTiles = tilesForBox(
    minLat: bounds.minLat,
    maxLat: bounds.maxLat,
    minLng: bounds.minLng,
    maxLng: bounds.maxLng,
    tileZoom: zc,
  );
  final visible = {for (final t in visibleTiles) (zc: zc, x: t.x, y: t.y)};

  final tilesPerSide = 1 << zc;
  final xs = visibleTiles.map((t) => t.x);
  final ys = visibleTiles.map((t) => t.y);
  final minX = xs.reduce(min) - ringDepth;
  final maxX = xs.reduce(max) + ringDepth;
  final minY = ys.reduce(min) - ringDepth;
  final maxY = ys.reduce(max) + ringDepth;

  final prefetch = <PatinaTileKey>{};
  for (var x = minX; x <= maxX; x++) {
    if (x < 0 || x >= tilesPerSide) continue;
    for (var y = minY; y <= maxY; y++) {
      if (y < 0 || y >= tilesPerSide) continue;
      final key = (zc: zc, x: x, y: y);
      if (!visible.contains(key)) prefetch.add(key);
    }
  }

  return (composeZoom: zc, visible: visible, prefetch: prefetch);
}

/// One remembered camera settle: the pose plus the on-screen viewport size
/// it was reported with, needed together to re-derive a needed set.
typedef _Settle = ({
  CameraPosition pose,
  double viewportWidthPx,
  double viewportHeightPx,
});

/// Drives per-tile [PatinaTileFrame] production. Every tunable is
/// constructor-settable with a production default so retuning breaks zero
/// tests.
class PatinaOverlayNotifier extends Notifier<Map<String, PatinaTileFrame>> {
  PatinaOverlayNotifier({
    this.pitchSpanFactorCap = kDefaultPatinaPitchSpanFactorCap,
    this.composeZoomOffset = kDefaultPatinaComposeZoomOffset,
    this.minComposeZoom = kDefaultPatinaMinComposeZoom,
    this.maxComposeZoom = kDefaultPatinaMaxComposeZoom,
    this.ringDepth = kDefaultPatinaRingDepth,
    this.maxDecodedTiles = kDefaultPatinaMaxDecodedTiles,
    this.maxComposeTileCache = kDefaultPatinaMaxComposeTileCache,
    this.bitmapSizePx = kDefaultPatinaBitmapSizePx,
    this.tileZoom = kDefaultPatinaTileZoom,
    this.transform = const PatinaTransform(),
    this.roadWidths = const RoadWidthTable(),
    String Function()? apiKeyGetter,
  }) : apiKeyGetter = apiKeyGetter ?? _defaultApiKeyGetter;

  final double pitchSpanFactorCap;
  final int composeZoomOffset;
  final int minComposeZoom;
  final int maxComposeZoom;
  final int ringDepth;
  final int maxDecodedTiles;
  final int maxComposeTileCache;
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

  /// Bumps on a far-cell change or a palette arrival — a cached
  /// [PatinaTileFrame] carries the version it was composed at, so a needed
  /// tile whose cache predates the current version is stale and recomposes
  /// (visible tiles first, since they're enqueued first).
  int _contentVersion = 0;

  /// Cancellation is a generation counter, not a token: disabling mid-flight
  /// bumps this, and any in-flight/deferred work notices at its next
  /// checkpoint and drops its result silently. A needed-set change never
  /// goes through this — an in-flight tile compose always finishes and
  /// caches its result even if the tile has since fallen out of the needed
  /// set (see [_composeTile]).
  int _generation = 0;

  bool _disposed = false;

  int _currentZc = -1;
  Set<PatinaTileKey> _currentVisibleKeys = {};
  Map<String, PatinaTileFrame> _published = {};

  /// Composed-tile LRU: insertion order doubles as recency order, mirroring
  /// [PatinaTileFetcher]'s own cache.
  final Map<PatinaTileKey, PatinaTileFrame> _tileCache = {};

  /// Main-isolate decode cache: mercator-fraction features already decoded
  /// for a given *data* tile, reused by the next compose that needs it
  /// instead of re-running MVT decode.
  final Map<TileKey, ClassifiedTileFeatures> _decodedTileCache = {};

  final List<PatinaTileKey> _visibleQueue = [];
  final List<PatinaTileKey> _prefetchQueue = [];
  final Set<PatinaTileKey> _queuedKeys = {};
  PatinaTileKey? _inFlightKey;
  bool _draining = false;

  /// True between `build` deciding a far/palette change needs a recompose
  /// and the deferred [_runDeferredReconcile] microtask actually running —
  /// [whenIdle] must see busy immediately, before that microtask fires.
  bool _deferredPending = false;
  Completer<void>? _idle;

  @override
  Map<String, PatinaTileFrame> build() {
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
      _published = {};
      _currentVisibleKeys = {};
      _visibleQueue.clear();
      _prefetchQueue.clear();
      _queuedKeys.clear();
      _inFlightKey = null;
      _deferredPending = false;
      return {};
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
      _contentVersion++;
      final settle = _lastSettle;
      // A far-cell change or a palette arrival always recomposes every
      // currently-needed tile whose cache predates the new version — the
      // viewport hasn't moved, but either what's claimed under it or the
      // colours it repaints with has.
      if (settle != null) {
        _deferredPending = true;
        final gen = _generation;
        unawaited(_runDeferredReconcile(settle, gen));
      }
    }

    return _published;
  }

  /// The settle entry `map_screen` calls once the camera comes to rest,
  /// with the real on-screen viewport size the needed set sizes against.
  /// No-ops while disabled.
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
    _reconcile(_neededSetFor(_lastSettle!));
  }

  /// Completes once no compose pass is in flight, queued, or deferred —
  /// lets a test await a definitive settle instead of a fixed delay.
  Future<void> whenIdle() {
    if (!_isBusy) return Future.value();
    return (_idle ??= Completer<void>()).future;
  }

  bool get _isBusy => _draining || _deferredPending;

  void _maybeCompleteIdle() {
    if (_isBusy) return;
    final idle = _idle;
    _idle = null;
    idle?.complete();
  }

  /// A `build`-triggered reconcile can publish a cache hit with zero
  /// `await`s — Riverpod forbids a synchronous state write from inside
  /// `build` itself, so this always yields once first, deferring the actual
  /// work past `build`'s own synchronous return. [onCameraIdle] calls
  /// [_reconcile] directly instead, since it never runs inside `build`.
  Future<void> _runDeferredReconcile(_Settle settle, int gen) async {
    await Future<void>.value();
    _deferredPending = false;
    // Generation-only, not `_disposed`: a bare rebuild (e.g. the style
    // palette settling) fires `ref.onDispose` too, not just a real
    // disable/teardown — see the same rationale in `_composeTile`.
    if (gen != _generation) {
      _maybeCompleteIdle();
      return;
    }
    _reconcile(_neededSetFor(settle));
    _maybeCompleteIdle();
  }

  PatinaNeededSet _neededSetFor(_Settle settle) => patinaNeededSetForPose(
    settle.pose,
    viewportWidthPx: settle.viewportWidthPx,
    viewportHeightPx: settle.viewportHeightPx,
    pitchSpanFactorCap: pitchSpanFactorCap,
    composeZoomOffset: composeZoomOffset,
    minComposeZoom: minComposeZoom,
    maxComposeZoom: maxComposeZoom,
    ringDepth: ringDepth,
  );

  /// Applies a freshly computed needed set: drops queued jobs that fell out
  /// of it, reprioritises jobs whose class (visible/prefetch) changed,
  /// publishes any visible tile that's already cache-fresh with no compose
  /// needed, enqueues everything else, then prunes stale-band published
  /// tiles and kicks the drain loop.
  ///
  /// Short-circuits to [_clearForEmptyWorld] when there are no far cells at
  /// all — every compose tile would otherwise encode and upload a fully
  /// transparent bitmap for a world with nothing to paint.
  void _reconcile(PatinaNeededSet needed) {
    if ((_lastFar ?? const <FarCell>[]).isEmpty) {
      _clearForEmptyWorld();
      return;
    }
    _currentZc = needed.composeZoom;
    _currentVisibleKeys = needed.visible;
    final allNeeded = {...needed.visible, ...needed.prefetch};

    _visibleQueue.removeWhere((k) => !allNeeded.contains(k));
    _prefetchQueue.removeWhere((k) => !allNeeded.contains(k));
    _queuedKeys.removeWhere((k) => !allNeeded.contains(k));

    _visibleQueue.removeWhere((k) {
      if (needed.visible.contains(k)) return false;
      _prefetchQueue.add(k); // demoted: still needed, only as prefetch now
      return true;
    });
    _prefetchQueue.removeWhere((k) {
      if (!needed.visible.contains(k)) return false;
      _visibleQueue.add(k); // promoted: a prefetched neighbour is on screen
      return true;
    });

    for (final key in needed.visible) {
      final published = _published[patinaTileSourceId(key)];
      if (published != null && published.version == _contentVersion) continue;
      final cached = _tileCache[key];
      if (cached != null && cached.version == _contentVersion) {
        _publish(cached);
        continue;
      }
      _enqueue(key, _visibleQueue);
    }
    for (final key in needed.prefetch) {
      final cached = _tileCache[key];
      if (cached != null && cached.version == _contentVersion) continue;
      _enqueue(key, _prefetchQueue);
    }

    _pruneUnneededPublishedTiles();
    _kickDrain();
  }

  /// Drops every not-yet-started job and any published tile for a far-cell
  /// list that's gone empty. A job already in flight still finishes and
  /// caches its result (the class invariant above), but [_currentVisibleKeys]
  /// being empty means [_composeTile] won't publish it.
  void _clearForEmptyWorld() {
    _visibleQueue.clear();
    _prefetchQueue.clear();
    _queuedKeys.clear();
    _currentVisibleKeys = {};
    if (_published.isEmpty) return;
    _published = {};
    state = {};
  }

  void _enqueue(PatinaTileKey key, List<PatinaTileKey> queue) {
    if (key == _inFlightKey) return; // already running; result handled there
    if (!_queuedKeys.add(key)) return; // already queued in either class
    queue.add(key);
  }

  void _kickDrain() {
    if (_draining) return;
    _draining = true;
    unawaited(_drainLoop());
  }

  Future<void> _drainLoop() async {
    while (true) {
      final job = _popNextJob();
      if (job == null) break;
      _inFlightKey = job;
      await _composeTile(job);
      _inFlightKey = null;
    }
    _draining = false;
    _maybeCompleteIdle();
  }

  /// Visible before prefetch; FIFO within a class.
  PatinaTileKey? _popNextJob() {
    if (_visibleQueue.isNotEmpty) {
      final key = _visibleQueue.removeAt(0);
      _queuedKeys.remove(key);
      return key;
    }
    if (_prefetchQueue.isNotEmpty) {
      final key = _prefetchQueue.removeAt(0);
      _queuedKeys.remove(key);
      return key;
    }
    return null;
  }

  Future<void> _composeTile(PatinaTileKey key) async {
    final myGeneration = _generation;
    final version = _contentVersion;
    try {
      final bounds = tileLatLngBounds(zoom: key.zc, x: key.x, y: key.y);
      final box = MercatorBox.forLatLngBox(
        minLat: bounds.minLat,
        maxLat: bounds.maxLat,
        minLng: bounds.minLng,
        maxLng: bounds.maxLng,
        bitmapSizePx: bitmapSizePx,
      );
      final dataTiles = _dataTilesForComposeTile(key.zc, key.x, key.y);

      final composeTiles = <PatinaComposeTile>[];
      final toFetch = <({int x, int y})>[];
      for (final t in dataTiles) {
        final dataKey = (tileX: t.x, tileY: t.y);
        final cachedDecode = _decodedTileCache.remove(dataKey);
        if (cachedDecode != null) {
          _decodedTileCache[dataKey] = cachedDecode; // bumps LRU recency
          composeTiles.add(
            PatinaComposeTile.decoded(
              tileX: t.x,
              tileY: t.y,
              decoded: cachedDecode,
            ),
          );
        } else {
          toFetch.add(t);
        }
      }

      final apiKey = apiKeyGetter();
      final fetcher = ref.read(patinaTileFetcherProvider);
      final fetchWatch = Stopwatch()..start();
      final fetchedBytes = await Future.wait([
        for (final t in toFetch)
          fetcher.tileBytes(tileZoom, t.x, t.y, apiKey: apiKey),
      ]);
      fetchWatch.stop();
      // Generation-only: a bare rebuild (e.g. the style palette settling)
      // fires `ref.onDispose` too, not just a real disable/teardown, so
      // `_disposed` only gets checked at the final commit point below.
      if (_generation != myGeneration) return;

      for (var i = 0; i < toFetch.length; i++) {
        composeTiles.add(
          PatinaComposeTile.raw(
            tileX: toFetch[i].x,
            tileY: toFetch[i].y,
            bytes: fetchedBytes[i],
          ),
        );
      }

      final input = PatinaComposeInput(
        tiles: composeTiles,
        tileZoom: tileZoom,
        cells: _lastFar ?? const [],
        box: box,
        transform: transform,
        originals: originals,
        referenceHueDeg: referenceHueDeg,
        settledZoom: _lastSettle!.pose.zoom,
        roadWidths: roadWidths,
      );

      final sceneWatch = Stopwatch()..start();
      final output = await Isolate.run(() => composePatinaScene(input));
      sceneWatch.stop();
      if (_generation != myGeneration) return;

      _rememberDecodedTiles(output.decodedTiles);

      final paintWatch = Stopwatch()..start();
      final picture = paintPatinaScene(
        output.scene,
        bitmapSizePx: bitmapSizePx,
      );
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
        '[PATINA] tile=${key.zc}/${key.x}/${key.y} '
        'decodedTiles=${output.decodedTiles.length}/${dataTiles.length} '
        'fetch=${fetchWatch.elapsedMilliseconds}ms '
        'scene=${sceneWatch.elapsedMilliseconds}ms '
        'paint=${paintWatch.elapsedMilliseconds}ms '
        'encode=${encodeWatch.elapsedMilliseconds}ms',
      );

      if (_disposed || _generation != myGeneration) return;
      final frame = PatinaTileFrame(
        key: key,
        pngBytes: pngBytes,
        quad: _toLatLngQuad(bounds),
        version: version,
      );
      _cacheTile(frame);
      if (_currentVisibleKeys.contains(key)) {
        _publish(frame);
        _pruneUnneededPublishedTiles();
      }
    } catch (e, st) {
      // No cache entry on failure — the scheduler retries naturally next
      // time this tile is still in the needed set.
      faultLog.report(e, st, context: 'patinaOverlay');
      debugPrint('[PATINA] tile=${key.zc}/${key.x}/${key.y} failed: $e');
    }
  }

  /// The data tile(s) (at the fixed [tileZoom]) covering compose tile
  /// `(zc, x, y)` — a compose tile at or finer than [tileZoom] sits inside
  /// exactly one data tile (its ancestor); one coarser spans every data
  /// tile nested under it (see [_quadtreeTilesAtZoom]).
  List<({int x, int y})> _dataTilesForComposeTile(int zc, int x, int y) =>
      _quadtreeTilesAtZoom(zc, x, y, tileZoom);

  /// Every tile at [newZc] whose bounds cover [oldKey] — one tile when
  /// coarsening (the exact parent, `newZc == oldKey.zc` included), several
  /// when refining (the exact children). Drives the band-transition rule:
  /// an old-band published tile is only dropped once every tile covering it
  /// at the new zoom is itself published (see
  /// [_pruneUnneededPublishedTiles]).
  Set<PatinaTileKey> _tilesCoveringOldTileAtNewZoom(
    PatinaTileKey oldKey,
    int newZc,
  ) => _quadtreeTilesAtZoom(
    oldKey.zc,
    oldKey.x,
    oldKey.y,
    newZc,
  ).map((t) => (zc: newZc, x: t.x, y: t.y)).toSet();

  /// Drops a published tile that's no longer needed. A same-band tile
  /// (a plain pan) is dropped the moment it falls out of the current
  /// visible set — nothing else can flash, it's the same resolution.
  /// A superseded-band tile is dropped immediately if it no longer
  /// overlaps anything on screen, otherwise only once every current-band
  /// tile covering it has itself published — so the old crust never
  /// flashes to nothing while its replacement is still composing.
  void _pruneUnneededPublishedTiles() {
    final toRemove = <String>[];
    for (final frame in _published.values) {
      final key = frame.key;
      if (key.zc == _currentZc) {
        if (!_currentVisibleKeys.contains(key)) toRemove.add(frame.sourceId);
        continue;
      }
      final covering = _tilesCoveringOldTileAtNewZoom(key, _currentZc);
      final coveringVisible = covering.intersection(_currentVisibleKeys);
      if (coveringVisible.isEmpty) {
        toRemove.add(frame.sourceId); // no longer on screen at all
        continue;
      }
      final allReady = coveringVisible.every(
        (k) => _published.containsKey(patinaTileSourceId(k)),
      );
      if (allReady) toRemove.add(frame.sourceId);
    }
    if (toRemove.isEmpty) return;
    final next = Map.of(_published);
    for (final id in toRemove) {
      next.remove(id);
    }
    _published = next;
    state = next;
  }

  void _publish(PatinaTileFrame frame) {
    if (identical(_published[frame.sourceId], frame)) return;
    final next = Map.of(_published)..[frame.sourceId] = frame;
    _published = next;
    state = next;
  }

  void _cacheTile(PatinaTileFrame frame) {
    _tileCache.remove(frame.key);
    _tileCache[frame.key] = frame;
    if (_tileCache.length > maxComposeTileCache) {
      _tileCache.remove(_tileCache.keys.first);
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
    NotifierProvider<PatinaOverlayNotifier, Map<String, PatinaTileFrame>>(
      PatinaOverlayNotifier.new,
      name: 'patinaOverlay',
    );

/// Every tile at [toZoom] covering grid tile `(fromZoom, x, y)` in the
/// standard XYZ/quadtree scheme: one ancestor when [toZoom] is coarser than
/// or equal to [fromZoom] (found by right-shifting the coordinates), every
/// descendant when finer (left-shifting, then enumerating the resulting
/// `2^shift` square of children) — exact integer tile-grid math, no lat/lng
/// involved.
List<({int x, int y})> _quadtreeTilesAtZoom(
  int fromZoom,
  int x,
  int y,
  int toZoom,
) {
  if (toZoom <= fromZoom) {
    final shift = fromZoom - toZoom;
    return [(x: x >> shift, y: y >> shift)];
  }
  final shift = toZoom - fromZoom;
  final span = 1 << shift;
  final xBase = x << shift;
  final yBase = y << shift;
  return [
    for (var dx = 0; dx < span; dx++)
      for (var dy = 0; dy < span; dy++) (x: xBase + dx, y: yBase + dy),
  ];
}

/// Corner order fixed by the plugin's [LatLngQuad]: topLeft, topRight,
/// bottomRight, bottomLeft (clockwise from the north-west corner).
LatLngQuad _toLatLngQuad(TileLatLngBounds b) => LatLngQuad(
  topLeft: LatLng(b.maxLat, b.minLng),
  topRight: LatLng(b.maxLat, b.maxLng),
  bottomRight: LatLng(b.minLat, b.maxLng),
  bottomLeft: LatLng(b.minLat, b.minLng),
);
