/// The scheduler-driven vector patina pipeline (see
/// `docs/patina-vector-plan.md`, "Architecture"): [PatinaVectorOverlayNotifier]
/// owns one [CellScheduler], one [CellGeometryCache], and its own decoded-
/// data-tile LRU, executing the commands [CellScheduler] emits against the
/// real geometry builder / publish layer. Published state is an immutable
/// `Map<int, PatinaShardFrame>` keyed by shard id — `features/map` binding
/// code (a later lot) diffs consecutive snapshots into
/// `addGeoJsonSource`/`setGeoJsonSource`/`setLayerProperties`/`removeLayer`+
/// `removeSource` calls: a shard appearing means add, disappearing means
/// remove, a bumped `paintVersion` on the same shard id means a paint-only
/// update (same packed-geometry identity, no source republish).
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maplibre_gl/maplibre_gl.dart' show CameraPosition;

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show CornerPair, GroundPoint;
import 'package:geo_social/core/engines/patina_render/cell_bounds.dart';
import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart';
import 'package:geo_social/core/engines/patina_render/cell_geometry_cache.dart';
import 'package:geo_social/core/engines/patina_render/cell_scheduler.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart'
    show TileFrame;
import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/engines/patina_render/patina_layer_style.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/engines/patina_render/shard_geojson.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import 'package:geo_social/core/observability/memory_probe_provider.dart';
import './map_fetch_provider.dart';
import './patina_overlay_provider.dart' show patinaTileFetcherProvider;
import './patina_style_palette.dart';

/// MVT fetch zoom default — the tileset's maxzoom, where building geometry
/// carries its finest generalisation (coarser fetches bake z14-simplified
/// footprints into cells that render beside the basemap's z15 detail).
/// Deliberately its own constant rather than an import from the bitmap
/// pipeline: `patina_overlay_provider.dart` dies in the strip lot
/// (`docs/patina-vector-plan.md`, lot 9) and this file must not depend on
/// anything that won't outlive it.
const int kDefaultPatinaVectorTileZoom = 15;

/// Decoded-data-tile LRU bound default — same idiom and default bound as
/// the bitmap pipeline's own decode cache, deliberately duplicated for the
/// same reason as [kDefaultPatinaVectorTileZoom].
const int kDefaultPatinaVectorMaxDecodedTiles = 64;

/// Acquisition high-water mark default: the fraction of the geometry
/// cache's own budget at or above which [CellScheduler.onBudgetPressure]
/// halts band-sourced builds (`docs/patina-vector-plan.md`'s Tunables).
const double kDefaultPatinaCacheHighWaterFraction = 0.85;

/// Floor [PatinaVectorOverlayNotifier.onMemoryPressure] never shrinks the
/// cache budget below.
const int kDefaultPatinaCacheMinBudgetBytes = 8 * 1024 * 1024;

/// The [CellGeometryCache] version every entry is stored/read under. No
/// per-data-tile content/version notion exists to reuse from the bitmap
/// pipeline (its own content version tracks composed *tiles*, not raw MVT
/// data), so every cached [CellGeometry] shares this one constant and never
/// goes stale by version; invalidation instead rides
/// [PatinaVectorOverlayNotifier]'s own generation counter.
const int kPatinaVectorCellTileVersion = 0;

/// The MVT extent every fetched data tile decodes against — the vector
/// tile spec default every real MapTiler layer shares.
const int _kMvtExtent = 4096;

String _defaultApiKeyGetter() => dotenv.env['MAPTILER_API_KEY']!;

/// One shard's colour+width paint: the four `patina_layer_style.dart`
/// colour expressions, the road/waterway pair bundled with their own width
/// (`PatinaLinePaint` — `setLayerProperties` serialises every field
/// including nulls, so colour can never ship without width).
typedef PatinaShardPaint = ({
  List<Object> groundFillColor,
  List<Object> buildingFillColor,
  PatinaLinePaint roadLine,
  PatinaLinePaint waterwayLine,
});

/// One shard's publish frame: its packed geometry ([members]) and its
/// resolved paint ([paint]), independently versioned. A recolour republishes
/// the same [members] identity with [paintVersion] bumped — the binding
/// layer (`ui/patina_vector_binding.dart`) diffs on that to skip a source
/// republish and send a paint-properties-only update.
///
/// [members] retains its packed [CellGeometry] objects for as long as this
/// frame stays published — shared references into whatever the cell cache
/// holds, not copies — even after the LRU evicts its own entry, since a
/// style reload needs to re-assemble this shard's GeoJSON from scratch
/// (`PatinaVectorBinding.onStyleLoaded`) with no fetch/rebuild available at
/// that point. This is the published-set bound `patinaVectorPublishedBytes`
/// reports: the geometry no eviction policy can reclaim.
class PatinaShardFrame {
  const PatinaShardFrame({
    required this.shardId,
    required this.members,
    required this.paint,
    required this.paintVersion,
  });

  final int shardId;
  final List<ShardMember> members;
  final PatinaShardPaint paint;
  final int paintVersion;
}

/// One data tile's decode-cache key — deliberately local rather than
/// imported, for the same reason as [kDefaultPatinaVectorTileZoom].
typedef _TileKey = ({int tileX, int tileY});

/// One shard-build cell's input to [_buildShardGeometry]: either an
/// already-cached [CellGeometry] ([cached] non-null, [tiles] unused) or a
/// cache miss's raw materials — its own mercator-fraction [boundary] plus
/// its already-decoded/classified [tiles] — to build fresh. Plain data
/// throughout, so a list of these can cross an [Isolate.run] boundary.
typedef _ShardBuildCellInput = ({
  String cellId,
  List<GroundPoint> boundary,
  CellGeometry? cached,
  List<CellDataTile> tiles,
});

/// [_buildShardGeometry]'s result: every member's packed geometry in cell
/// order (hit or freshly built) — the exact list a [PatinaShardFrame]
/// publishes and retains — plus just the freshly [built] ones for the
/// caller's own `cache.put`. GeoJSON assembly happens later, at publish/
/// re-add time (`ui/patina_vector_binding.dart`'s `_addShard`), never here —
/// nothing keeps an assembled copy alive.
typedef _ShardBuildResult = ({
  List<ShardMember> members,
  Map<String, CellGeometry> built,
});

/// Builds whatever geometry is missing from [inputs] — the pure,
/// synchronous unit [PatinaVectorOverlayNotifier] hands to `Isolate.run`
/// unchanged.
_ShardBuildResult _buildShardGeometry(
  List<_ShardBuildCellInput> inputs,
  int tileZoom,
) {
  final members = <ShardMember>[];
  final built = <String, CellGeometry>{};
  for (final input in inputs) {
    final geometry =
        input.cached ??
        buildCellGeometry(
          cellBoundary: input.boundary,
          tileZoom: tileZoom,
          tiles: input.tiles,
        );
    if (input.cached == null) built[input.cellId] = geometry;
    members.add((input.cellId, geometry));
  }
  return (members: members, built: built);
}

/// Sum of every member's own packed [CellGeometry.byteSizeBytes] — the
/// currency both the `[PATINA-VEC]` publish log and the
/// `patinaVectorPublishedBytes` gauge report in, reusing the same
/// byte-accounting the cell cache budget is measured in rather than
/// inventing a second counter.
int _packedBytes(List<ShardMember> members) =>
    members.fold(0, (sum, member) => sum + member.$2.byteSizeBytes);

/// A shard's lifecycle as this notifier itself has observed it through the
/// commands [CellScheduler] emitted — [CellScheduler]'s own registry is
/// private and exposes no query, so this is the local mirror the publish
/// gate (see [PatinaVectorOverlayNotifier._handleBuildShard]) reads instead.
enum _ShardLifecycle { building, published, removed }

/// Drives [PatinaShardFrame] production and publish. Every tunable is
/// constructor-settable with a production default so retuning breaks zero
/// tests.
class PatinaVectorOverlayNotifier extends Notifier<Map<int, PatinaShardFrame>> {
  PatinaVectorOverlayNotifier({
    this.tileZoom = kDefaultPatinaVectorTileZoom,
    this.maxDecodedTiles = kDefaultPatinaVectorMaxDecodedTiles,
    this.highWaterFraction = kDefaultPatinaCacheHighWaterFraction,
    this.minBudgetBytes = kDefaultPatinaCacheMinBudgetBytes,
    this.transform = const PatinaTransform(),
    this.roadWidths = const RoadWidthTable(),
    this.overWidthFactor = kDefaultPatinaRoadOverWidthFactor,
    CellScheduler? scheduler,
    CellGeometryCache? cache,
    String Function()? apiKeyGetter,
  }) : _scheduler = scheduler ?? CellScheduler(),
       _cache = cache ?? CellGeometryCache(),
       apiKeyGetter = apiKeyGetter ?? _defaultApiKeyGetter;

  final int tileZoom;
  final int maxDecodedTiles;
  final double highWaterFraction;
  final int minBudgetBytes;
  final PatinaTransform transform;
  final RoadWidthTable roadWidths;
  final double overWidthFactor;
  final String Function() apiKeyGetter;

  final CellScheduler _scheduler;
  final CellGeometryCache _cache;

  /// Every classified feature class's own original sRGB colour — mirrors
  /// `patina_overlay_provider.dart`'s own `originals` field: the live
  /// style's loaded palette once [patinaStylePaletteProvider] resolves,
  /// [kDefaultBaseColors] while loading or on error.
  Map<String, ui.Color> get originals => _originals;
  Map<String, ui.Color> _originals = kDefaultBaseColors;
  Map<String, ui.Color>? _lastAppliedOriginals;

  /// The reference hue [transform] blends every class's target hue
  /// against — [originals]' own `background` hue.
  double get referenceHueDeg => _referenceHueDeg;
  double _referenceHueDeg = srgbToOklch(kDefaultBaseColors['background']!).h;

  /// Every road/waterway style layer's own raw `line-width` JSON, once
  /// [patinaStyleLineWidthsProvider] resolves — empty while loading or on
  /// error, which `roadLineWidthExpression`/`waterwayLinePaint` already
  /// treat as "no live style data for this layer" (the ground-true
  /// fallback), so there's no separate not-yet-loaded state to track here.
  Map<String, Object> get styleLineWidths => _styleLineWidths;
  Map<String, Object> _styleLineWidths = const {};
  Map<String, Object>? _lastAppliedLineWidths;

  List<FarCell> _lastFar = const [];
  Map<String, FarCell> _farById = const {};

  int _generation = 0;
  bool _disposed = false;
  bool _draining = false;

  /// True between `build` scheduling a deferred far/palette reaction and
  /// that reaction actually starting — [whenIdle] must see busy immediately,
  /// before the deferred microtask fires (mirrors
  /// `patina_overlay_provider.dart`'s own `_deferredPending`).
  bool _deferredPending = false;
  Completer<void>? _idle;

  Map<int, PatinaShardFrame> _published = {};
  final Map<int, _ShardLifecycle> _shardLifecycle = {};

  /// Main-isolate decode cache: mercator-fraction classified features
  /// already decoded for a given data tile, reused by the next cell that
  /// needs it instead of re-running MVT decode.
  final Map<_TileKey, ClassifiedTileFeatures> _decodedTileCache = {};

  static const _kCacheBytesGauge = 'patinaVectorCacheBytes';
  static const _kShardCountGauge = 'patinaVectorShardCount';
  static const _kPublishedBytesGauge = 'patinaVectorPublishedBytes';

  /// Sum of every published frame's own [_packedBytes] — the geometry the
  /// published set alone keeps resident regardless of what the LRU has
  /// evicted (see [PatinaShardFrame]'s own doc).
  int get _publishedBytes => [
    for (final frame in _published.values) _packedBytes(frame.members),
  ].fold(0, (sum, bytes) => sum + bytes);

  @override
  Map<int, PatinaShardFrame> build() {
    _disposed = false;
    final probe = ref.watch(memoryProbeProvider);
    probe.registerGauge(_kCacheBytesGauge, () => _cache.totalBytes);
    probe.registerGauge(_kShardCountGauge, () => _published.length);
    probe.registerGauge(_kPublishedBytesGauge, () => _publishedBytes);
    ref.onDispose(() {
      _disposed = true;
      probe.unregisterGauge(_kCacheBytesGauge);
      probe.unregisterGauge(_kShardCountGauge);
      probe.unregisterGauge(_kPublishedBytesGauge);
    });

    final far = ref.watch(mapDataProvider.select((s) => s.far));
    final farChanged = !identical(far, _lastFar);

    final paletteAsync = ref.watch(patinaStylePaletteProvider);
    final resolvedOriginals = paletteAsync.maybeWhen(
      data: (palette) => palette,
      orElse: () => kDefaultBaseColors,
    );
    final paletteChanged = !identical(resolvedOriginals, _lastAppliedOriginals);
    if (paletteChanged) {
      _lastAppliedOriginals = resolvedOriginals;
      _originals = resolvedOriginals;
      _referenceHueDeg = srgbToOklch(resolvedOriginals['background']!).h;
    }

    final lineWidthsAsync = ref.watch(patinaStyleLineWidthsProvider);
    final resolvedLineWidths = lineWidthsAsync.maybeWhen(
      data: (widths) => widths,
      orElse: () => const <String, Object>{},
    );
    final lineWidthsChanged = !identical(
      resolvedLineWidths,
      _lastAppliedLineWidths,
    );
    if (lineWidthsChanged) {
      _lastAppliedLineWidths = resolvedLineWidths;
      _styleLineWidths = resolvedLineWidths;
    }

    if (farChanged || paletteChanged || lineWidthsChanged) {
      _lastFar = far;
      _farById = {for (final cell in far) cell.cellId: cell};
      _generation++;
      final gen = _generation;
      _deferredPending = true;
      unawaited(
        _deferredFarPaletteReaction(
          far: farChanged ? far : null,
          recolourAll: paletteChanged || lineWidthsChanged,
          gen: gen,
        ),
      );
    }

    return _published;
  }

  /// Completes once no build is in flight, queued, or deferred — lets a
  /// test await a definitive settle instead of a fixed delay.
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

  Future<void> _deferredFarPaletteReaction({
    required List<FarCell>? far,
    required bool recolourAll,
    required int gen,
  }) async {
    await Future<void>.value();
    _deferredPending = false;
    // Generation-only, not `_disposed`: `ref.onDispose` fires before every
    // rebuild, not just a real teardown (see the class-level rebuild-guard
    // invariant in `features/map/context.md`).
    if (gen != _generation) {
      _maybeCompleteIdle();
      return;
    }
    if (far != null) _scheduler.onFarCellsChanged(far);
    if (recolourAll) _recolourShards(_published.keys.toSet());
    _kickDrain();
  }

  /// The settle entry `map_screen` calls once the camera comes to rest —
  /// forwards to [CellScheduler.onSettle], then drains and executes
  /// whatever commands that produces.
  void onCameraIdle(
    CameraPosition pose,
    List<CornerPair> pairs, {
    required ({double lat, double lng}) userLocation,
    double devicePixelRatio = 1.0,
  }) {
    _scheduler.onSettle(
      cornerPairs: pairs,
      userLocation: userLocation,
      cameraTarget: (lat: pose.target.latitude, lng: pose.target.longitude),
    );
    _kickDrain();
  }

  /// Shrinks the geometry cache under memory pressure — never below
  /// [minBudgetBytes] — then re-evaluates the budget governor.
  void onMemoryPressure() {
    final next = _cache.totalBytes ~/ 2;
    _cache.resize(next < minBudgetBytes ? minBudgetBytes : next);
    _evaluateBudget();
  }

  void _kickDrain() {
    if (_draining) return;
    _draining = true;
    unawaited(_drainLoop());
  }

  Future<void> _drainLoop() async {
    while (true) {
      final commands = _scheduler.takeCommands();
      if (commands.isEmpty) break;
      for (final command in commands) {
        await _applyCommand(command);
      }
    }
    _draining = false;
    _maybeCompleteIdle();
  }

  Future<void> _applyCommand(SchedulerCommand command) async {
    switch (command) {
      case RemoveShard(:final shardId):
        _handleRemoveShard(shardId);
      case RecolourShards(:final shardIds):
        _recolourShards(shardIds);
      case BuildShard(:final shardId, :final cells):
        await _handleBuildShard(shardId, cells);
    }
  }

  void _handleRemoveShard(int shardId) {
    _shardLifecycle[shardId] = _ShardLifecycle.removed;
    if (!_published.containsKey(shardId)) return;
    final next = Map.of(_published)..remove(shardId);
    _published = next;
    state = next;
  }

  /// Rebuilds each of [shardIds]' own paint bundle from the current
  /// strengths and republishes with the same [PatinaShardFrame.members]
  /// identity and a bumped `paintVersion`. Member order comes from the
  /// published frame itself — the single owner of that order, so it cannot
  /// drift from the feature ids `assembleShardGeoJson` stamped — and a
  /// shard not currently published (already removed, or this notifier
  /// never tracked it) is skipped, no geometry work either way. Prints one `[PATINA-VEC] recolour` span over
  /// the whole batch (colour resolution is cheap per shard; timing each
  /// individually would mostly report noise) — `shards=` counts only the
  /// ones actually recoloured, not [shardIds]' own possibly-stale size, and
  /// the line is skipped entirely when nothing was.
  void _recolourShards(Set<int> shardIds) {
    final colourWatch = Stopwatch()..start();
    var recoloured = 0;
    for (final shardId in shardIds) {
      final frame = _published[shardId];
      if (frame == null) continue;
      final cellIds = [for (final member in frame.members) member.$1];
      final paint = _resolvePaint(cellIds);
      _publishFrame(
        PatinaShardFrame(
          shardId: shardId,
          members: frame.members,
          paint: paint,
          paintVersion: frame.paintVersion + 1,
        ),
      );
      recoloured++;
    }
    colourWatch.stop();
    if (recoloured > 0) {
      debugPrint(
        '[PATINA-VEC] recolour shards=$recoloured '
        'colour=${colourWatch.elapsedMilliseconds}ms',
      );
    }
  }

  Future<void> _handleBuildShard(int shardId, List<FarCell> cells) async {
    _shardLifecycle[shardId] = _ShardLifecycle.building;
    final myGeneration = _generation;
    final fetcher = ref.read(patinaTileFetcherProvider);
    // buildWatch spans fetch/decode through the isolate geometry build —
    // the vector-side analogue of the bitmap notifier's own fetch+scene
    // timing; publishWatch spans everything after (colour resolution,
    // pending-command drain, the publish gate) — see the `[PATINA-VEC]`
    // print at the bottom of the try block, which fires only on an actual
    // publish (a build superseded before the gate reports nothing, same as
    // the bitmap notifier's own compose-tile idiom prints nothing on drop).
    final buildWatch = Stopwatch()..start();
    try {
      final inputs = <_ShardBuildCellInput>[];
      for (final cell in cells) {
        final cached = _cache.get(
          cell.cellId,
          tileVersion: kPatinaVectorCellTileVersion,
        );
        if (cached != null) {
          inputs.add((
            cellId: cell.cellId,
            boundary: const [],
            cached: cached,
            tiles: const [],
          ));
          continue;
        }
        final boundary = cellBoundaryToMercator(cell.boundary);
        final tileCoords = tilesForCellBoundary(boundary, tileZoom: tileZoom);
        final tiles = <CellDataTile>[];
        for (final coord in tileCoords) {
          final key = (tileX: coord.x, tileY: coord.y);
          var decoded = _decodedTileCache.remove(key);
          if (decoded != null) {
            _decodedTileCache[key] = decoded; // bumps LRU recency
          } else {
            final bytes = await fetcher.tileBytes(
              tileZoom,
              coord.x,
              coord.y,
              apiKey: apiKeyGetter(),
            );
            decoded = decodeTileFeaturesBytes(
              bytes,
              TileFrame(
                tileX: coord.x,
                tileY: coord.y,
                tileZoom: tileZoom,
                extent: _kMvtExtent,
              ),
            );
            _rememberDecodedTile(key, decoded);
          }
          tiles.add((tileX: coord.x, tileY: coord.y, features: decoded));
        }
        inputs.add((
          cellId: cell.cellId,
          boundary: boundary,
          cached: null,
          tiles: tiles,
        ));
      }

      // `tileZoom` is captured into a local first: reading `this.tileZoom`
      // directly inside the closure below would capture `this` itself
      // (unsendable — it holds this notifier's `Completer`, scheduler,
      // etc), not just the `int` value.
      final buildTileZoom = tileZoom;
      final result = await Isolate.run(
        () => _buildShardGeometry(inputs, buildTileZoom),
      );
      buildWatch.stop();
      final publishWatch = Stopwatch()..start();

      for (final entry in result.built.entries) {
        _cache.put(
          entry.key,
          entry.value,
          tileVersion: kPatinaVectorCellTileVersion,
        );
      }
      if (result.built.isNotEmpty) _evaluateBudget();

      final memberCellIds = [for (final member in result.members) member.$1];
      final paint = _resolvePaint(memberCellIds);

      // Commands emitted while this build was in flight (e.g. an eviction
      // from a concurrent settle) haven't reached this notifier's own
      // state yet — fold them in now so the gate below sees this shard's
      // true lifecycle. `CellScheduler` guarantees no second `BuildShard`
      // can appear here: it never emits one while this shard's own is
      // still outstanding.
      for (final pending in _scheduler.takeCommands()) {
        await _applyCommand(pending);
      }

      final stillBuilding =
          _shardLifecycle[shardId] == _ShardLifecycle.building;
      if (myGeneration != _generation || _disposed || !stillBuilding) {
        _scheduler.onShardBuilt(shardId);
        return;
      }

      _shardLifecycle[shardId] = _ShardLifecycle.published;
      _publishFrame(
        PatinaShardFrame(
          shardId: shardId,
          members: result.members,
          paint: paint,
          paintVersion: 0,
        ),
      );
      publishWatch.stop();
      final packedBytes = _packedBytes(result.members);
      debugPrint(
        '[PATINA-VEC] shard=$shardId cells=${cells.length} '
        'build=${buildWatch.elapsedMilliseconds}ms '
        'publish=${publishWatch.elapsedMilliseconds}ms '
        'packedBytes=${packedBytes ~/ 1024}KB',
      );
      _scheduler.onShardBuilt(shardId);
    } catch (e, st) {
      faultLog.report(e, st, context: 'patinaVectorOverlay');
      _shardLifecycle.remove(shardId);
      _scheduler.onShardBuildFailed(shardId);
    }
  }

  /// [cellIds] is always the shard's own published member order, in the
  /// exact index sequence [assembleShardGeoJson] assigns member labels
  /// from — [PatinaShardFrame.members]' own cellId order, whether freshly
  /// built (first publish) or carried over from the existing frame
  /// (recolour) — so this is exactly the label-index mapping
  /// `patina_layer_style.dart`'s outer match needs, with no separate
  /// bookkeeping to keep in sync.
  PatinaShardPaint _resolvePaint(List<String> cellIds) {
    final strengths = <PatinaCellStrength>[
      for (final cellId in cellIds)
        if (_farById.containsKey(cellId))
          (cellId: cellId, strength: _farById[cellId]!.patina),
    ];
    final cellColors = resolvePatinaCellColors(
      palette: _originals,
      referenceHueDeg: _referenceHueDeg,
      cellStrengths: strengths,
      transform: transform,
    );
    return (
      groundFillColor: groundFillColorExpression(cellColors, cellIds),
      buildingFillColor: buildingFillColorExpression(cellColors, cellIds),
      roadLine: roadLinePaint(
        cellColors,
        cellIds,
        roadWidths: roadWidths,
        overWidthFactor: overWidthFactor,
        styleLineWidths: _styleLineWidths,
        onUntranslatableWidth: _reportWidthFallback,
      ),
      waterwayLine: waterwayLinePaint(
        cellColors,
        cellIds,
        overWidthFactor: overWidthFactor,
        styleLineWidths: _styleLineWidths,
        onUntranslatableWidth: _reportWidthFallback,
      ),
    );
  }

  /// Surfaces a style layer whose width expression couldn't be translated —
  /// `patina_layer_style.dart`'s `roadLineWidthExpression`/
  /// `waterwayLinePaint` stay pure Dart and never log themselves, so this is
  /// the one place that actually does: a restyle that breaks the
  /// class-only-field assumption must announce itself, never render
  /// silently wrong.
  void _reportWidthFallback(String layerId, Set<String> untranslatableFields) {
    final message =
        '[PATINA] road width fallback: style layer "$layerId" reads '
        'untranslatable field(s) ${untranslatableFields.join(', ')} — '
        'using ground-true width';
    debugPrint(message);
    faultLog.report(
      StateError(message),
      StackTrace.current,
      context: 'patinaVectorRoadWidth',
    );
  }

  void _publishFrame(PatinaShardFrame frame) {
    final next = Map.of(_published)..[frame.shardId] = frame;
    _published = next;
    state = next;
  }

  void _evaluateBudget() {
    final halted = _cache.totalBytes >= highWaterFraction * _cache.budgetBytes;
    _scheduler.onBudgetPressure(halted);
    _kickDrain();
  }

  void _rememberDecodedTile(_TileKey key, ClassifiedTileFeatures features) {
    _decodedTileCache.remove(key);
    _decodedTileCache[key] = features;
    if (_decodedTileCache.length > maxDecodedTiles) {
      _decodedTileCache.remove(_decodedTileCache.keys.first);
    }
  }
}

final patinaVectorOverlayProvider =
    NotifierProvider<PatinaVectorOverlayNotifier, Map<int, PatinaShardFrame>>(
      PatinaVectorOverlayNotifier.new,
      name: 'patinaVectorOverlay',
    );
