/// The settle-driven patina pipeline: world-aligned compose tiles at a
/// camera-zoom-derived grid zoom ([patinaComposeZoomForCameraZoom]), each
/// composed independently and cached by tile key. On a camera settle, a
/// far-cell change, or the live style palette ([patinaStylePaletteProvider])
/// arriving, [PatinaOverlayNotifier] recomputes the needed tile set
/// ([patinaNeededSetForPose]: the settle's true view quad covered by
/// on-screen VISIBLE tiles, mixed-zoom in the far field, plus a same-zoom
/// prefetch ring around each) and schedules per-tile composes — visible
/// before prefetch, serial (one compose in flight at a time), a needed-set
/// change reprioritising the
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

import 'package:geo_social/core/engines/map_render/view_quad.dart';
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
/// zoom (see [_tileKeysOverlap]).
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

/// Grid-zoom offset default: the compose grid zoom trails the floored
/// camera zoom by this much (see [patinaComposeZoomForCameraZoom]) — one
/// level coarser keeps a compose tile's on-screen texel density sharp
/// across the whole band it's clamped to before the next floor crossing.
const int kDefaultPatinaComposeZoomOffset = 1;

/// Compose grid zoom clamps — see [patinaComposeZoomForCameraZoom]. The
/// floor also bounds MVT fetch fan-in: a compose tile at [
/// kDefaultPatinaTileZoom] or finer sits inside one data tile, and the floor
/// caps how many data tiles a coarser compose can span.
const int kDefaultPatinaMinComposeZoom = 13;
const int kDefaultPatinaMaxComposeZoom = 18;

/// Prefetch ring depth default: how many tiles deep around the on-screen
/// VISIBLE set get pre-composed (see [patinaNeededSetForPose]) so a small
/// pan or zoom finds its next tile already cached.
const int kDefaultPatinaRingDepth = 1;

/// How many zooms coarser than the settle's compose zoom the far field of a
/// [lodTileCover] cover may be served at (see [patinaNeededSetForPose]). 0
/// keeps every tile at the settle's own zoom — true-quad culling with the
/// LoD descent inert — until the LoD promise itself is settled.
const int kDefaultPatinaMaxLodDrop = 0;

/// The LoD descent's split threshold `T` (see [lodTileCover]), in physical
/// device px: 2048 is the 1:1 texel-per-physical-px bound for the
/// [kDefaultPatinaBitmapSizePx] bitmap. [patinaNeededSetForPose] divides it
/// by the settle's own devicePixelRatio before handing it to [lodTileCover],
/// which works in logical px — otherwise the same logical threshold reads as
/// a different sharpness bound on every panel.
const double kDefaultPatinaLodSplitThresholdPx = 2048.0;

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

/// One settle's tile need: [visible] is every on-screen tile — a single
/// zoom under the bbox fallback, a mixed-zoom [lodTileCover] cut otherwise —
/// ordered by measured screen extent descending (the scheduler composes the
/// biggest on-screen gap first; each key carries its own grid zoom, so
/// there's no shared `composeZoom` to hang off the set itself). [prefetch]
/// primes each visible tile's own-zoom neighbours ahead of camera motion,
/// excluding anything in [visible] or overlapping it at another zoom
/// (ancestor/descendant — see [_tileKeysOverlap]).
typedef PatinaNeededSet = ({
  List<PatinaTileKey> visible,
  Set<PatinaTileKey> prefetch,
});

/// Resolves a settle into its needed set. [cornerPairs] are the settle's
/// four screen-corner/ground unprojections in `(0,0), (W,0), (0,H), (W,H)`
/// order — `map_screen`'s `toLatLng` calls, or its region-corner fallback.
///
/// Fits [GroundToScreen.fromPairs] and covers the view quad with
/// [lodTileCover] (dropping up to [maxLodDrop] zooms in the far field, split
/// at [splitThresholdPx] physical device px — divided by [devicePixelRatio]
/// before reaching [lodTileCover], which works in logical px). Falls back to
/// the axis-aligned bbox coverage — [ringDepth]'s rectangular ring as
/// prefetch, world-bounds clamped — when the fit is degenerate or
/// [forceAxisAlignedCoverage] is set (the A/B harness's control arm).
PatinaNeededSet patinaNeededSetForPose(
  CameraPosition pose, {
  required List<CornerPair> cornerPairs,
  int composeZoomOffset = kDefaultPatinaComposeZoomOffset,
  int minComposeZoom = kDefaultPatinaMinComposeZoom,
  int maxComposeZoom = kDefaultPatinaMaxComposeZoom,
  int ringDepth = kDefaultPatinaRingDepth,
  int maxLodDrop = kDefaultPatinaMaxLodDrop,
  double splitThresholdPx = kDefaultPatinaLodSplitThresholdPx,
  double devicePixelRatio = 1.0,
  bool forceAxisAlignedCoverage = false,
}) {
  final zc = patinaComposeZoomForCameraZoom(
    pose.zoom,
    composeZoomOffset: composeZoomOffset,
    minComposeZoom: minComposeZoom,
    maxComposeZoom: maxComposeZoom,
  );

  final groundCorners = [for (final p in cornerPairs) p.ground];
  final fit = GroundToScreen.fromPairs(cornerPairs);
  if (fit == null || forceAxisAlignedCoverage) {
    return _fallbackNeededSet(
      zc: zc,
      groundCorners: groundCorners,
      ringDepth: ringDepth,
    );
  }

  // cornerPairs arrive in Z order (TL, TR, BL, BR); Sutherland-Hodgman
  // clipping needs the perimeter cycle, so the last two swap.
  final quad = [
    groundCorners[0],
    groundCorners[1],
    groundCorners[3],
    groundCorners[2],
  ];

  final lodTiles = lodTileCover(
    quad: quad,
    groundToScreen: fit,
    fullZoom: zc,
    maxDrop: maxLodDrop,
    minZoom: minComposeZoom,
    splitThresholdPx: splitThresholdPx / devicePixelRatio,
  )..sort((a, b) => b.screenExtentPx.compareTo(a.screenExtentPx));

  final visible = [for (final t in lodTiles) (zc: t.z, x: t.x, y: t.y)];
  final visibleSet = visible.toSet();

  final prefetch = <PatinaTileKey>{};
  for (final key in visible) {
    final tilesPerSide = 1 << key.zc;
    for (var dx = -ringDepth; dx <= ringDepth; dx++) {
      for (var dy = -ringDepth; dy <= ringDepth; dy++) {
        if (dx == 0 && dy == 0) continue;
        final nx = key.x + dx;
        final ny = key.y + dy;
        if (nx < 0 || nx >= tilesPerSide || ny < 0 || ny >= tilesPerSide) {
          continue;
        }
        final candidate = (zc: key.zc, x: nx, y: ny);
        if (visibleSet.contains(candidate)) continue;
        if (visible.any((v) => _tileKeysOverlap(candidate, v))) continue;
        prefetch.add(candidate);
      }
    }
  }

  return (visible: visible, prefetch: prefetch);
}

/// Axis-aligned coverage: every tile under the ground bbox of
/// [groundCorners] at [zc], plus a rectangular [ringDepth] margin around it
/// as prefetch, world-bounds clamped — the degenerate-fit fallback and the
/// A/B control arm.
PatinaNeededSet _fallbackNeededSet({
  required int zc,
  required List<GroundPoint> groundCorners,
  required int ringDepth,
}) {
  final visibleTiles = _tilesForGroundBox(groundCorners, zc);
  final visible = [for (final t in visibleTiles) (zc: zc, x: t.x, y: t.y)];
  final visibleSet = visible.toSet();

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
      if (!visibleSet.contains(key)) prefetch.add(key);
    }
  }

  return (visible: visible, prefetch: prefetch);
}

/// [tilesForBox] over [corners]' own ground bbox — the shared bbox-to-tiles
/// step behind both [_fallbackNeededSet] and the AABB-equivalent cost metric
/// [PatinaOverlayNotifier._reconcile] prints.
List<({int x, int y})> _tilesForGroundBox(List<GroundPoint> corners, int zoom) {
  final westmost = corners.map((p) => p.mx).reduce(min);
  final eastmost = corners.map((p) => p.mx).reduce(max);
  final northmost = corners.map((p) => p.my).reduce(min);
  final southmost = corners.map((p) => p.my).reduce(max);
  return tilesForBox(
    minLat: latDegFromMercatorYFraction(southmost),
    maxLat: latDegFromMercatorYFraction(northmost),
    minLng: westmost * 360 - 180,
    maxLng: eastmost * 360 - 180,
    tileZoom: zoom,
  );
}

/// Whether grid tiles [a] and [b] cover any of the same ground: identical
/// tiles at equal zoom, or an ancestor/descendant pair at unequal zoom
/// (checked by right-shifting the finer key's coordinates onto the
/// coarser's grid). Shared by prefetch exclusion and published-tile
/// pruning — the one overlap test a mixed-zoom cover needs everywhere.
bool _tileKeysOverlap(PatinaTileKey a, PatinaTileKey b) {
  if (a.zc == b.zc) return a.x == b.x && a.y == b.y;
  final coarser = a.zc < b.zc ? a : b;
  final finer = a.zc < b.zc ? b : a;
  final shift = finer.zc - coarser.zc;
  return (finer.x >> shift) == coarser.x && (finer.y >> shift) == coarser.y;
}

/// One remembered camera settle: the pose, the corner pairs it settled with,
/// and the devicePixelRatio it read alongside them — all three needed
/// together to re-derive a needed set.
typedef _Settle = ({
  CameraPosition pose,
  List<CornerPair> pairs,
  double devicePixelRatio,
});

/// Drives per-tile [PatinaTileFrame] production. Every tunable is
/// constructor-settable with a production default so retuning breaks zero
/// tests.
class PatinaOverlayNotifier extends Notifier<Map<String, PatinaTileFrame>> {
  PatinaOverlayNotifier({
    this.composeZoomOffset = kDefaultPatinaComposeZoomOffset,
    this.minComposeZoom = kDefaultPatinaMinComposeZoom,
    this.maxComposeZoom = kDefaultPatinaMaxComposeZoom,
    this.ringDepth = kDefaultPatinaRingDepth,
    this.maxLodDrop = kDefaultPatinaMaxLodDrop,
    this.splitThresholdPx = kDefaultPatinaLodSplitThresholdPx,
    this.forceAxisAlignedCoverage = false,
    this.maxDecodedTiles = kDefaultPatinaMaxDecodedTiles,
    this.maxComposeTileCache = kDefaultPatinaMaxComposeTileCache,
    this.bitmapSizePx = kDefaultPatinaBitmapSizePx,
    this.tileZoom = kDefaultPatinaTileZoom,
    this.transform = const PatinaTransform(),
    this.roadWidths = const RoadWidthTable(),
    String Function()? apiKeyGetter,
  }) : apiKeyGetter = apiKeyGetter ?? _defaultApiKeyGetter;

  final int composeZoomOffset;
  final int minComposeZoom;
  final int maxComposeZoom;
  final int ringDepth;
  final int maxLodDrop;
  final double splitThresholdPx;

  /// Forces every needed-set resolution through the axis-aligned bbox
  /// fallback regardless of fit quality — the A/B harness's control arm
  /// (`PATINA_QUAD=off`).
  final bool forceAxisAlignedCoverage;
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
  /// with the settle's four screen-corner/ground [pairs] the needed set
  /// derives from and the [devicePixelRatio] it read alongside them (the LoD
  /// split threshold is physical px — see [kDefaultPatinaLodSplitThresholdPx]
  /// — so the needed set must know the panel density it's resolving for).
  /// Remembered even while disabled so enabling composes immediately.
  void onCameraIdle(
    CameraPosition pose,
    List<CornerPair> pairs, {
    double devicePixelRatio = 1.0,
  }) {
    _lastSettle = (
      pose: pose,
      pairs: pairs,
      devicePixelRatio: devicePixelRatio,
    );
    if (!ref.read(patinaOverlayEnabledProvider)) return;
    _reconcile(_lastSettle!, _neededSetFor(_lastSettle!));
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
    _reconcile(settle, _neededSetFor(settle));
    _maybeCompleteIdle();
  }

  PatinaNeededSet _neededSetFor(_Settle settle) => patinaNeededSetForPose(
    settle.pose,
    cornerPairs: settle.pairs,
    composeZoomOffset: composeZoomOffset,
    minComposeZoom: minComposeZoom,
    maxComposeZoom: maxComposeZoom,
    ringDepth: ringDepth,
    maxLodDrop: maxLodDrop,
    splitThresholdPx: splitThresholdPx,
    devicePixelRatio: settle.devicePixelRatio,
    forceAxisAlignedCoverage: forceAxisAlignedCoverage,
  );

  /// Applies a freshly computed needed set: drops queued jobs that fell out
  /// of it, reprioritises jobs whose class (visible/prefetch) changed,
  /// publishes any visible tile that's already cache-fresh with no compose
  /// needed, enqueues everything else, then prunes stale published tiles and
  /// kicks the drain loop. Prints one `[PATINA] need` cost-metric summary —
  /// tile counts by zoom, visible/prefetch totals, and the tile count the
  /// axis-aligned bbox coverage would have given over the same settle
  /// ([_tilesForGroundBox] at [settle]'s own zoom) — the before/after
  /// culling number the A/B harness reads off stdout.
  ///
  /// Short-circuits to [_clearForEmptyWorld] when there are no far cells at
  /// all — every compose tile would otherwise encode and upload a fully
  /// transparent bitmap for a world with nothing to paint.
  void _reconcile(_Settle settle, PatinaNeededSet needed) {
    if ((_lastFar ?? const <FarCell>[]).isEmpty) {
      _clearForEmptyWorld();
      return;
    }
    _currentVisibleKeys = needed.visible.toSet();

    final byZoom = <int, int>{};
    for (final key in needed.visible) {
      byZoom[key.zc] = (byZoom[key.zc] ?? 0) + 1;
    }
    final zoomsSorted = byZoom.keys.toList()..sort();
    final tilesSummary = zoomsSorted.map((z) => '$z: ${byZoom[z]}').join(', ');
    final settleZc = patinaComposeZoomForCameraZoom(
      settle.pose.zoom,
      composeZoomOffset: composeZoomOffset,
      minComposeZoom: minComposeZoom,
      maxComposeZoom: maxComposeZoom,
    );
    final aabbEquivalent = _tilesForGroundBox([
      for (final p in settle.pairs) p.ground,
    ], settleZc).length;
    debugPrint(
      '[PATINA] need tiles={$tilesSummary} '
      'visible=${needed.visible.length} '
      'prefetch=${needed.prefetch.length} '
      'aabbEquivalent=$aabbEquivalent',
    );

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

      // Rasterisation and PNG compression timed apart: they're the two
      // candidate costs the encode levers split over (raster-thread handoff
      // vs replacing the engine's PNG path), so the span must say which
      // dominates on a given device.
      final rasterWatch = Stopwatch()..start();
      final image = await picture.toImage(
        bitmapSizePx.toInt(),
        bitmapSizePx.toInt(),
      );
      rasterWatch.stop();
      final pngWatch = Stopwatch()..start();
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
      pngWatch.stop();

      debugPrint(
        '[PATINA] tile=${key.zc}/${key.x}/${key.y} '
        'decodedTiles=${output.decodedTiles.length}/${dataTiles.length} '
        'fetch=${fetchWatch.elapsedMilliseconds}ms '
        'scene=${sceneWatch.elapsedMilliseconds}ms '
        'paint=${paintWatch.elapsedMilliseconds}ms '
        'raster=${rasterWatch.elapsedMilliseconds}ms '
        'png=${pngWatch.elapsedMilliseconds}ms',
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

  /// The MVT fetch zoom for a compose at grid zoom [zc]: one level finer —
  /// enough that a coarser compose still only spans the 2x2 children one
  /// quadtree step down — capped at [tileZoom], the finest the tileset
  /// actually offers. Fan-in per compose is at most 4 data tiles at any
  /// [zc], since [minComposeZoom] no longer bounds it (see
  /// [kDefaultPatinaMinComposeZoom]'s own doc).
  /// The data tile(s) (at the fixed [tileZoom]) covering compose tile
  /// `(zc, x, y)` — a compose tile at or finer than [tileZoom] sits inside
  /// exactly one data tile (its ancestor); one coarser spans every data
  /// tile nested under it (see [_quadtreeTilesAtZoom]).
  List<({int x, int y})> _dataTilesForComposeTile(int zc, int x, int y) =>
      _quadtreeTilesAtZoom(zc, x, y, tileZoom);

  /// Drops a published tile that's no longer needed, zoom-agnostically: a
  /// tile still in [_currentVisibleKeys] is untouched; one that isn't is
  /// dropped immediately if no visible tile overlaps it at all (genuinely
  /// off-screen, at any zoom), otherwise kept until every visible tile
  /// overlapping it ([_tileKeysOverlap] — same-zoom identity or an
  /// ancestor/descendant pair across zooms) has itself published — so the
  /// old crust never flashes to nothing while its replacement is still
  /// composing.
  void _pruneUnneededPublishedTiles() {
    final toRemove = <String>[];
    for (final frame in _published.values) {
      final key = frame.key;
      if (_currentVisibleKeys.contains(key)) continue;
      final covering = _currentVisibleKeys.where(
        (v) => _tileKeysOverlap(key, v),
      );
      if (covering.isEmpty) {
        toRemove.add(frame.sourceId); // no longer on screen at all
        continue;
      }
      final allReady = covering.every(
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
