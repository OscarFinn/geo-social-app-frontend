/// Byte-accounted LRU cache of per-cell packed geometry (see
/// `docs/patina-vector-plan.md`, "Cell cache"): keyed by cell id, entries
/// carry the `tileVersion` they were built from so a caller can detect a
/// stale hit without a separate invalidation pass. Pure Dart, no Flutter
/// imports — isolate-safe like the rest of this directory.
library;

import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart';

/// Cache budget default: 32MB (`32 * 1024 * 1024` bytes) of packed geometry
/// (`docs/patina-vector-plan.md`'s "Tunables").
const int kDefaultPatinaCellGeometryCacheBudgetBytes = 32 * 1024 * 1024;

/// One cached entry: [geometry] plus the [tileVersion] it was built from.
class _CellGeometryCacheEntry {
  const _CellGeometryCacheEntry({
    required this.geometry,
    required this.tileVersion,
  });

  final CellGeometry geometry;
  final int tileVersion;
}

/// Map insertion order doubles as recency order (mirroring
/// `features/map/patina_overlay_provider.dart`'s decode-cache idiom): [get]
/// bumps a hit to the end, [put] evicts from the front until [totalBytes]
/// is back at or under [budgetBytes]. [sweep] is the separate out-of-range
/// hook a caller drives as acquisition bands shift — it evicts by
/// predicate, not by recency.
class CellGeometryCache {
  CellGeometryCache({
    int budgetBytes = kDefaultPatinaCellGeometryCacheBudgetBytes,
  }) : _budgetBytes = budgetBytes; // ignore: prefer_initializing_formals

  int _budgetBytes;

  /// The live budget — [resize] is the only way to change it after
  /// construction.
  int get budgetBytes => _budgetBytes;

  final Map<String, _CellGeometryCacheEntry> _entries = {};

  int _totalBytes = 0;

  /// Sum of every live entry's [CellGeometry.byteSizeBytes] — always `<=`
  /// [budgetBytes]; an oversized [put] is rejected rather than breaking
  /// that invariant.
  int get totalBytes => _totalBytes;

  /// Live entry count.
  int get length => _entries.length;

  /// Returns the geometry cached for [id] if it was built from
  /// [tileVersion], bumping its LRU recency. An entry present under a
  /// different [tileVersion] is stale: it is evicted and this returns
  /// null, same as a plain miss.
  CellGeometry? get(String id, {required int tileVersion}) {
    final entry = _entries[id];
    if (entry == null) return null;
    if (entry.tileVersion != tileVersion) {
      _remove(id);
      return null;
    }
    _entries.remove(id);
    _entries[id] = entry;
    return entry.geometry;
  }

  /// Stores [geometry] for [id] at [tileVersion], replacing any existing
  /// entry for [id]. An entry whose own [CellGeometry.byteSizeBytes]
  /// exceeds [budgetBytes] can never coexist with the invariant below, so
  /// it is rejected outright and the cache is left unchanged. Otherwise,
  /// least-recently-used entries are evicted until [totalBytes] is back at
  /// or under [budgetBytes].
  void put(String id, CellGeometry geometry, {required int tileVersion}) {
    final bytes = geometry.byteSizeBytes;
    if (bytes > budgetBytes) return;

    _remove(id);
    _entries[id] = _CellGeometryCacheEntry(
      geometry: geometry,
      tileVersion: tileVersion,
    );
    _totalBytes += bytes;

    while (_totalBytes > budgetBytes) {
      _remove(_entries.keys.first);
    }
  }

  /// Changes the live budget to [newBudgetBytes], evicting LRU entries
  /// immediately if it shrinks below [totalBytes] — `totalBytes <=
  /// budgetBytes` holds again as soon as this returns, same as after [put].
  void resize(int newBudgetBytes) {
    _budgetBytes = newBudgetBytes;
    while (_totalBytes > _budgetBytes) {
      _remove(_entries.keys.first);
    }
  }

  /// Removes every entry whose id fails [keep] — the out-of-range hook a
  /// caller drives when acquisition bands shift and cells fall outside
  /// every band.
  void sweep(bool Function(String id) keep) {
    final toRemove = [
      for (final id in _entries.keys)
        if (!keep(id)) id,
    ];
    for (final id in toRemove) {
      _remove(id);
    }
  }

  void _remove(String id) {
    final entry = _entries.remove(id);
    if (entry != null) {
      _totalBytes -= entry.geometry.byteSizeBytes;
    }
  }
}
