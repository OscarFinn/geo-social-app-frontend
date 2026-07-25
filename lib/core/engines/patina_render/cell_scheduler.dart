/// Pure command-emitting state machine for vector-patina cell acquisition
/// (see `docs/patina-vector-plan.md`, "Scheduler"). [CellScheduler] holds no
/// side effects of its own — every input method mutates internal queue/
/// registry state and appends [SchedulerCommand]s a caller drains with
/// [CellScheduler.takeCommands] and executes against the real geometry
/// builder / publish layer (lot 6). No Flutter/Riverpod/platform imports:
/// runs anywhere plain Dart runs.
library;

import 'dart:math';

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/cell_bounds.dart';
import 'package:geo_social/core/engines/patina_render/cell_clip.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/models/far_cell.dart';

/// One instruction for the caller to execute against the publish layer.
/// [CellScheduler] only ever emits these — it never touches a source, layer,
/// or controller itself.
sealed class SchedulerCommand {
  const SchedulerCommand();
}

/// Publish [cells] as a new shard under [shardId]: one GeoJSON source plus
/// its layer group (`docs/patina-vector-plan.md`, "Publish topology").
class BuildShard extends SchedulerCommand {
  const BuildShard(this.shardId, this.cells);

  final int shardId;
  final List<FarCell> cells;
}

/// Re-resolve colour for every shard in [shardIds] — some member cell's
/// strength changed or it dropped out of the crusted set (the plan's
/// recolour protocol; a dropped cell's match arm is simply omitted, which
/// paints it transparent).
class RecolourShards extends SchedulerCommand {
  const RecolourShards(this.shardIds);

  final Set<int> shardIds;
}

/// Drop [shardId]'s source/layers entirely: the dual eviction rule (see
/// [CellScheduler]) judged it no longer worth keeping resident.
class RemoveShard extends SchedulerCommand {
  const RemoveShard(this.shardId);

  final int shardId;
}

/// Shard size default: cells per acquisition batch (see
/// `docs/patina-vector-plan.md`, Tunables).
const int kDefaultCellSchedulerShardSize = 6;

/// Band hysteresis step, metres: a shard survives eviction while any member
/// cell sits within [kDefaultCellSchedulerBandCapMetres] plus this margin of
/// the user, even off-screen — the friction that stops a shard sitting right
/// at the cap from building and evicting every other settle.
const double kDefaultCellSchedulerBandStepMetres = 500;

/// Band acquisition radius, metres: how far beyond the view a non-visible
/// crusted cell still queues for background build-out.
const double kDefaultCellSchedulerBandCapMetres = 2500;

/// Pan-lookahead corridor length, metres, ahead of the settle-to-settle
/// movement vector.
const double kDefaultCellSchedulerLookAheadMetres = 1500;

/// Pan-lookahead corridor half-width, metres.
const double kDefaultCellSchedulerCorridorHalfWidthMetres = 500;

/// Minimum settle-to-settle movement, metres, before the corridor bias
/// applies — below this the movement vector is noise, not intent.
const double kDefaultCellSchedulerMovementFloorMetres = 50;

enum _ShardState { building, published, removed }

/// One registry entry: the cells a shard was built from (its geometry and
/// position never change once emitted, even if the live crusted set later
/// drops or re-values one of them) plus its lifecycle state.
class _ShardEntry {
  _ShardEntry(this.cells) : state = _ShardState.building;

  final List<FarCell> cells;
  _ShardState state;

  Iterable<String> get cellIds => cells.map((c) => c.cellId);
}

/// A candidate cell not yet assigned to a shard, ordered per the plan's
/// visible/band priority rules.
sealed class _QueueEntry {
  const _QueueEntry(this.cellId);

  final String cellId;
}

class _VisibleEntry extends _QueueEntry {
  const _VisibleEntry.projected(
    super.cellId, {
    required this.sortRow,
    required this.extent,
  }) : usesFallback = false,
       fallbackDistance = 0;

  const _VisibleEntry.fallback(super.cellId, {required double distance})
    : usesFallback = true,
      fallbackDistance = distance,
      sortRow = 0,
      extent = 0;

  final double sortRow;
  final double extent;
  final bool usesFallback;
  final double fallbackDistance;
}

class _BandEntry extends _QueueEntry {
  const _BandEntry(
    super.cellId, {
    required this.distance,
    required this.inCorridor,
  });

  final double distance;
  final bool inCorridor;
}

/// The settle-to-settle ground displacement in local planar metres, and its
/// length — precomputed once per settle since every band cell's corridor
/// test reuses it.
class _Movement {
  const _Movement({required this.dx, required this.dy, required this.len});

  final double dx;
  final double dy;
  final double len;
}

/// Everything a settle needs to classify cells, computed once per
/// [CellScheduler.onSettle] and reused by any [CellScheduler.onFarCellsChanged]
/// that arrives before the next settle.
class _SettleContext {
  const _SettleContext({
    required this.quad,
    required this.fit,
    required this.userLocation,
    required this.cameraTarget,
    required this.movement,
  });

  final List<GroundPoint> quad;
  final GroundToScreen? fit;
  final ({double lat, double lng}) userLocation;
  final ({double lat, double lng}) cameraTarget;
  final _Movement? movement;
}

/// Schedules crusted-cell shard acquisition from camera settles and far-cell
/// diffs (`docs/patina-vector-plan.md`, "Scheduler"). Visible crusted cells
/// (their mercator boundary clips non-empty against the settle's view quad)
/// always queue ahead of band cells (non-visible, within [bandCapMetres] of
/// the user); within each class, ordering follows the plan's screen-row/
/// extent and distance/corridor rules below. Cells group into shards of
/// [shardSize] in that queue order; at most one [BuildShard] is ever
/// outstanding, so the registry ([_shards]) is the single source of truth
/// for "already building or published, don't re-enqueue." Every tunable is
/// constructor-settable with a production default so retuning any of them
/// breaks zero tests.
class CellScheduler {
  CellScheduler({
    this.shardSize = kDefaultCellSchedulerShardSize,
    this.bandStepMetres = kDefaultCellSchedulerBandStepMetres,
    this.bandCapMetres = kDefaultCellSchedulerBandCapMetres,
    this.lookAheadMetres = kDefaultCellSchedulerLookAheadMetres,
    this.corridorHalfWidthMetres = kDefaultCellSchedulerCorridorHalfWidthMetres,
    this.movementFloorMetres = kDefaultCellSchedulerMovementFloorMetres,
  });

  final int shardSize;
  final double bandStepMetres;
  final double bandCapMetres;
  final double lookAheadMetres;
  final double corridorHalfWidthMetres;
  final double movementFloorMetres;

  /// The full crusted-cell replacement set from the last
  /// [onFarCellsChanged] call.
  Map<String, FarCell> _allCells = {};

  /// shardId -> its registry entry. Entries persist after removal (state
  /// [_ShardState.removed]) so a late [onShardBuilt] for an already-evicted
  /// shard can no-op instead of resurrecting it; a failed build's entry is
  /// deleted outright instead, since "failed" isn't a registry state.
  final Map<int, _ShardEntry> _shards = {};

  /// cellId -> shardId, present only while that shard is building or
  /// published — the dedup authority [_rebuildPending] checks against.
  final Map<String, int> _shardOfCell = {};

  int _nextShardId = 0;
  int? _inFlightShardId;
  bool _budgetHalted = false;

  _SettleContext? _lastSettle;
  ({double lat, double lng})? _lastCameraTarget;

  List<_VisibleEntry> _visiblePending = [];
  List<_BandEntry> _bandPending = [];

  final List<SchedulerCommand> _commands = [];

  /// A camera settle: recomputes the movement vector, re-derives visibility/
  /// banding for every crusted cell not already claimed by a live shard, runs
  /// the dual eviction rule against currently resident shards, then pumps the
  /// serial build gate. No debounce — every call fully recomputes.
  void onSettle({
    required List<CornerPair> cornerPairs,
    required ({double lat, double lng}) userLocation,
    required ({double lat, double lng}) cameraTarget,
  }) {
    final movement = _movementSince(cameraTarget);
    // Z order (TL, TR, BL, BR) swapped to the perimeter cycle (TL, TR, BR,
    // BL) for Sutherland-Hodgman clipping.
    final quad = [
      cornerPairs[0].ground,
      cornerPairs[1].ground,
      cornerPairs[3].ground,
      cornerPairs[2].ground,
    ];
    _lastSettle = _SettleContext(
      quad: quad,
      fit: GroundToScreen.fromPairs(cornerPairs),
      userLocation: userLocation,
      cameraTarget: cameraTarget,
      movement: movement,
    );
    _lastCameraTarget = cameraTarget;

    _evictShards();
    _rebuildPending();
    _pump();
  }

  /// The full crusted-cell replacement set changed. Diffs by cellId against
  /// the previous set: a strength change or a drop from the set on a
  /// published shard's member folds into one combined [RecolourShards]; new
  /// cells and cells that fell out of the pending queue are picked up by
  /// [_rebuildPending] against the last settle (held until the first settle
  /// arrives).
  void onFarCellsChanged(List<FarCell> cells) {
    final previous = _allCells;
    final next = {for (final cell in cells) cell.cellId: cell};

    final recoloured = <int>{};
    void notePublishedShardIfChanged(String cellId) {
      final shardId = _shardOfCell[cellId];
      if (shardId == null) return;
      if (_shards[shardId]?.state == _ShardState.published) {
        recoloured.add(shardId);
      }
    }

    for (final entry in next.entries) {
      final before = previous[entry.key];
      if (before != null && before.patina != entry.value.patina) {
        notePublishedShardIfChanged(entry.key);
      }
    }
    for (final cellId in previous.keys) {
      if (!next.containsKey(cellId)) notePublishedShardIfChanged(cellId);
    }

    _allCells = next;
    if (recoloured.isNotEmpty) _commands.add(RecolourShards(recoloured));

    _rebuildPending();
    _pump();
  }

  /// [shardId]'s build finished and published. A no-op when the shard was
  /// evicted while still building — the registry stays [_ShardState.removed]
  /// and the caller's own publish gate discards the built result (lot 6).
  void onShardBuilt(int shardId) {
    final shard = _shards[shardId];
    if (shard != null && shard.state == _ShardState.building) {
      shard.state = _ShardState.published;
    }
    _inFlightShardId = null;
    _pump();
  }

  /// [shardId]'s build failed. Its cells are freed from the dedup registry
  /// but not retried here — they only re-enter the queue via a later
  /// [onSettle] or [onFarCellsChanged] that still wants them.
  void onShardBuildFailed(int shardId) {
    final shard = _shards[shardId];
    if (shard != null && shard.state == _ShardState.building) {
      for (final cellId in shard.cellIds) {
        _shardOfCell.remove(cellId);
      }
      _shards.remove(shardId);
    }
    _inFlightShardId = null;
    _pump();
  }

  /// Toggles the budget governor. While halted, band-sourced [BuildShard]s
  /// stop emitting; visible-sourced ones are never affected (view coverage
  /// is contract). Clearing the halt resumes from whatever the queue
  /// currently holds — no separate resume bookkeeping.
  void onBudgetPressure(bool halted) {
    _budgetHalted = halted;
    _pump();
  }

  /// Whether [shardId] is currently in the [_ShardState.building] state —
  /// false once it publishes, gets evicted (a [RemoveShard] may land before
  /// the caller's own build finishes, e.g. a concurrent settle), or was
  /// never assigned. The caller's own publish gate reads this after
  /// draining pending commands to tell a genuinely still-building shard
  /// apart from one this registry has already moved on from.
  bool isShardBuilding(int shardId) =>
      _shards[shardId]?.state == _ShardState.building;

  /// Drains and returns every command queued since the last call.
  List<SchedulerCommand> takeCommands() {
    final drained = List<SchedulerCommand>.of(_commands);
    _commands.clear();
    return drained;
  }

  /// The movement vector from the previous settle's camera target to
  /// [cameraTarget], or null when there was no previous settle or the
  /// displacement is below [movementFloorMetres] (noise, not intent).
  _Movement? _movementSince(({double lat, double lng}) cameraTarget) {
    final previous = _lastCameraTarget;
    if (previous == null) return null;
    final offset = _metresOffset(previous, cameraTarget);
    final len = sqrt(offset.dx * offset.dx + offset.dy * offset.dy);
    if (len == 0 || len < movementFloorMetres) return null;
    return _Movement(dx: offset.dx, dy: offset.dy, len: len);
  }

  /// Rebuilds the visible/band pending queues from scratch: every crusted
  /// cell not already claimed by a live (building or published) shard,
  /// classified and reordered against the last settle. Empty (held) until
  /// the first settle arrives.
  void _rebuildPending() {
    final settle = _lastSettle;
    if (settle == null) {
      _visiblePending = [];
      _bandPending = [];
      return;
    }

    final visible = <_VisibleEntry>[];
    final band = <_BandEntry>[];
    for (final cell in _allCells.values) {
      if (_shardOfCell.containsKey(cell.cellId)) continue;
      final entry = _classify(cell, settle);
      switch (entry) {
        case _VisibleEntry e:
          visible.add(e);
        case _BandEntry e:
          band.add(e);
        case null:
          break;
      }
    }

    visible.sort((a, b) {
      if (a.usesFallback) {
        return a.fallbackDistance.compareTo(b.fallbackDistance);
      }
      final rowCompare = b.sortRow.compareTo(a.sortRow); // descending sy
      if (rowCompare != 0) return rowCompare;
      return b.extent.compareTo(a.extent); // descending extent
    });
    band.sort((a, b) {
      if (a.inCorridor != b.inCorridor) return a.inCorridor ? -1 : 1;
      return a.distance.compareTo(b.distance);
    });

    _visiblePending = visible;
    _bandPending = band;
  }

  /// Classifies one cell against [settle]: visible (its mercator boundary
  /// clips non-empty against the view quad), banded (non-visible but within
  /// [bandCapMetres] of the user), or dropped (neither).
  _QueueEntry? _classify(FarCell cell, _SettleContext settle) {
    final ring = cellBoundaryToMercator(cell.boundary);
    final clipped = clipRingToConvex(ring, settle.quad);
    final centroid = (lat: cell.lat, lng: cell.lng);

    if (clipped.isNotEmpty) {
      final fit = settle.fit;
      if (fit == null) {
        return _VisibleEntry.fallback(
          cell.cellId,
          distance: _distanceMetres(centroid, settle.userLocation),
        );
      }
      final screenPoints = [for (final p in clipped) fit.project(p.mx, p.my)];
      final ringCentroid = _vertexMean(clipped);
      final screenCentroid = fit.project(ringCentroid.mx, ringCentroid.my);
      final minSx = screenPoints.map((p) => p.sx).reduce(min);
      final maxSx = screenPoints.map((p) => p.sx).reduce(max);
      final minSy = screenPoints.map((p) => p.sy).reduce(min);
      final maxSy = screenPoints.map((p) => p.sy).reduce(max);
      return _VisibleEntry.projected(
        cell.cellId,
        sortRow: screenCentroid.sy,
        extent: max(maxSx - minSx, maxSy - minSy),
      );
    }

    final distance = _distanceMetres(centroid, settle.userLocation);
    if (distance > bandCapMetres) return null;
    final movement = settle.movement;
    final inCorridor =
        movement != null && _inCorridor(centroid, settle, movement);
    return _BandEntry(cell.cellId, distance: distance, inCorridor: inCorridor);
  }

  /// Whether [centroid] lies within the pan-lookahead corridor: ahead of
  /// [settle]'s camera target along [movement] by no more than
  /// [lookAheadMetres], and within [corridorHalfWidthMetres] of the ray.
  bool _inCorridor(
    ({double lat, double lng}) centroid,
    _SettleContext settle,
    _Movement movement,
  ) {
    final offset = _metresOffset(settle.cameraTarget, centroid);
    final ahead =
        (offset.dx * movement.dx + offset.dy * movement.dy) / movement.len;
    if (ahead < 0 || ahead > lookAheadMetres) return false;
    final perp =
        (offset.dx * movement.dy - offset.dy * movement.dx).abs() /
        movement.len;
    return perp <= corridorHalfWidthMetres;
  }

  /// Removes shards whose cells' rings all miss the current view quad AND
  /// all sit farther than [bandCapMetres] plus [bandStepMetres] of hysteresis
  /// from the user — evaluated fresh every settle, over each shard's own
  /// built-time cell snapshot (geometry never changes; the live crusted set
  /// might no longer even carry the cell).
  void _evictShards() {
    final settle = _lastSettle!;
    final toRemove = <int>[];
    for (final MapEntry(key: shardId, value: shard) in _shards.entries) {
      if (shard.state == _ShardState.removed) continue;
      final anyVisible = shard.cells.any((cell) {
        final ring = cellBoundaryToMercator(cell.boundary);
        return clipRingToConvex(ring, settle.quad).isNotEmpty;
      });
      if (anyVisible) continue;
      final allFar = shard.cells.every(
        (cell) =>
            _distanceMetres((
              lat: cell.lat,
              lng: cell.lng,
            ), settle.userLocation) >
            bandCapMetres + bandStepMetres,
      );
      if (allFar) toRemove.add(shardId);
    }
    for (final shardId in toRemove) {
      final shard = _shards[shardId]!;
      shard.state = _ShardState.removed;
      for (final cellId in shard.cellIds) {
        _shardOfCell.remove(cellId);
      }
      _commands.add(RemoveShard(shardId));
    }
  }

  /// Emits the next [BuildShard] if the serial gate is free: visible-sourced
  /// work always goes first, then band-sourced work unless the budget
  /// governor has halted it.
  void _pump() {
    if (_inFlightShardId != null) return;
    if (_visiblePending.isNotEmpty) {
      _emitShard(_takeChunk(_visiblePending));
      return;
    }
    if (!_budgetHalted && _bandPending.isNotEmpty) {
      _emitShard(_takeChunk(_bandPending));
    }
  }

  List<_QueueEntry> _takeChunk(List<_QueueEntry> queue) {
    final count = min(shardSize, queue.length);
    final chunk = queue.sublist(0, count);
    queue.removeRange(0, count);
    return chunk;
  }

  void _emitShard(List<_QueueEntry> chunk) {
    final cells = [for (final entry in chunk) _allCells[entry.cellId]!];
    final shardId = _nextShardId++;
    _shards[shardId] = _ShardEntry(cells);
    for (final cell in cells) {
      _shardOfCell[cell.cellId] = shardId;
    }
    _inFlightShardId = shardId;
    _commands.add(BuildShard(shardId, cells));
  }
}

GroundPoint _vertexMean(List<GroundPoint> ring) {
  var sumX = 0.0, sumY = 0.0;
  for (final p in ring) {
    sumX += p.mx;
    sumY += p.my;
  }
  return (mx: sumX / ring.length, my: sumY / ring.length);
}

/// Local planar offset from [from] to [to] in metres (equirectangular
/// approximation at their mean latitude) — east/north, so callers can both
/// measure distance and project onto a direction.
({double dx, double dy}) _metresOffset(
  ({double lat, double lng}) from,
  ({double lat, double lng}) to,
) {
  final latRad = (from.lat + to.lat) / 2 * pi / 180;
  return (
    dx: (to.lng - from.lng) * pi / 180 * cos(latRad) * kEarthRadiusMetres,
    dy: (to.lat - from.lat) * pi / 180 * kEarthRadiusMetres,
  );
}

double _distanceMetres(
  ({double lat, double lng}) a,
  ({double lat, double lng}) b,
) {
  final offset = _metresOffset(a, b);
  return sqrt(offset.dx * offset.dx + offset.dy * offset.dy);
}
