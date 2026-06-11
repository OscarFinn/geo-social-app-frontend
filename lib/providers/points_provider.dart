import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../api/posts_api.dart' as posts_api;
import '../models/filter_state.dart';
import '../models/post_point.dart';
import 'filter_provider.dart';
import 'location_provider.dart';

// ── Constants ─────────────────────────────────────────────────────────────────

/// Minimum GPS movement before a delta fetch is triggered.
const kMovementThresholdMetres = 50.0;

/// If the user jumps further than this the old and new readable discs don't
/// overlap, so a full refetch is cheaper and more correct than a delta.
const kNonOverlapDistanceMetres = kReadableRadiusMetres * 2;

/// Server-enforced readable radius around the user's position.
const kReadableRadiusMetres = 500.0;

// ── State ─────────────────────────────────────────────────────────────────────

class PointsState {
  const PointsState({
    this.points = const [],
    this.snapshotAt,
    this.statsSnapshotAt,
    this.lastFetchPosition,
    this.isLoading = false,
  });

  final List<PostPoint> points;
  final DateTime? snapshotAt;

  /// Snapshot used as `since` for the next `/posts/points/stats` poll.
  /// Initialised to [snapshotAt] after the first full fetch; advances
  /// independently of [snapshotAt] after each [PointsNotifier.refreshScores].
  final DateTime? statsSnapshotAt;

  final Position? lastFetchPosition;
  final bool isLoading;

  PointsState copyWith({
    List<PostPoint>? points,
    DateTime? snapshotAt,
    DateTime? statsSnapshotAt,
    Position? lastFetchPosition,
    bool? isLoading,
  }) =>
      PointsState(
        points: points ?? this.points,
        snapshotAt: snapshotAt ?? this.snapshotAt,
        statsSnapshotAt: statsSnapshotAt ?? this.statsSnapshotAt,
        lastFetchPosition: lastFetchPosition ?? this.lastFetchPosition,
        isLoading: isLoading ?? this.isLoading,
      );
}

// ── API abstraction ───────────────────────────────────────────────────────────

abstract class PointsApi {
  Future<({List<PostPoint> points, DateTime snapshotAt})> getPoints({
    required double lat,
    required double lng,
    required FilterState filter,
  });

  Future<({List<PostPoint> upserts, List<String> removedIds, DateTime snapshotAt})>
      getPointsChanged({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    required FilterState filter,
  });

  Future<({List<({String id, int score})> stats, DateTime snapshotAt})> getPointsStats({
    required double lat,
    required double lng,
    required DateTime since,
    required FilterState filter,
  });
}

class _RealPointsApi implements PointsApi {
  @override
  Future<({List<PostPoint> points, DateTime snapshotAt})> getPoints({
    required double lat,
    required double lng,
    required FilterState filter,
  }) =>
      posts_api.getPoints(
        lat: lat,
        lng: lng,
        from: filter.from,
        months: filter.months,
      );

  @override
  Future<({List<PostPoint> upserts, List<String> removedIds, DateTime snapshotAt})>
      getPointsChanged({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    required FilterState filter,
  }) =>
          posts_api.getPointsChanged(
            lat: lat,
            lng: lng,
            prevLat: prevLat,
            prevLng: prevLng,
            since: since,
            from: filter.from,
            months: filter.months,
          );

  @override
  Future<({List<({String id, int score})> stats, DateTime snapshotAt})> getPointsStats({
    required double lat,
    required double lng,
    required DateTime since,
    required FilterState filter,
  }) =>
      posts_api.getPointsStats(
        lat: lat,
        lng: lng,
        since: since,
        from: filter.from,
        months: filter.months,
      );
}

final pointsApiProvider = Provider<PointsApi>((ref) => _RealPointsApi(), name: 'pointsApi');

// ── Notifier ──────────────────────────────────────────────────────────────────

class PointsNotifier extends Notifier<PointsState> {
  bool _disposed = false;

  @override
  PointsState build() {
    ref.onDispose(() => _disposed = true);

    ref.listen(locationProvider, (_, next) {
      next.whenData(_onPosition);
    });

    ref.listen(filterProvider, (prev, next) {
      if (prev == next) return;
      final position = ref.read(locationProvider).value;
      if (position != null) _fullFetch(position);
    });

    return const PointsState(isLoading: true);
  }

  void _onPosition(Position position) {
    final lastFetch = state.lastFetchPosition;

    if (lastFetch == null) {
      _fullFetch(position);
      return;
    }

    final dist = Geolocator.distanceBetween(
      lastFetch.latitude, lastFetch.longitude,
      position.latitude, position.longitude,
    );

    // Apply local disc filter on every tick regardless of fetch path.
    final filtered = _filterToDisc(state.points, position);

    if (dist > kNonOverlapDistanceMetres) {
      _fullFetch(position);
    } else if (dist > kMovementThresholdMetres) {
      _set(state.copyWith(points: filtered));
      _deltaFetch(position, lastFetch);
    } else {
      _set(state.copyWith(points: filtered));
    }
  }

  Future<void> _fullFetch(Position position) async {
    final filter = ref.read(filterProvider);
    _set(state.copyWith(isLoading: true));
    try {
      final result = await ref.read(pointsApiProvider).getPoints(
            lat: position.latitude,
            lng: position.longitude,
            filter: filter,
          );
      _set(PointsState(
        points: result.points,
        snapshotAt: result.snapshotAt,
        statsSnapshotAt: result.snapshotAt,
        lastFetchPosition: position,
      ));
    } catch (_) {
      _set(state.copyWith(isLoading: false));
    }
  }

  Future<void> _deltaFetch(Position position, Position prevPosition) async {
    final snapshot = state.snapshotAt;
    if (snapshot == null) {
      // No snapshot means we never completed a full fetch — fall back.
      _fullFetch(position);
      return;
    }

    final filter = ref.read(filterProvider);
    try {
      final result = await ref.read(pointsApiProvider).getPointsChanged(
            lat: position.latitude,
            lng: position.longitude,
            prevLat: prevPosition.latitude,
            prevLng: prevPosition.longitude,
            since: snapshot,
            filter: filter,
          );

      final byId = {for (final p in state.points) p.id: p};
      for (final u in result.upserts) {
        byId[u.id] = u;
      }
      for (final id in result.removedIds) {
        byId.remove(id);
      }

      _set(PointsState(
        points: _filterToDisc(byId.values.toList(), position),
        snapshotAt: result.snapshotAt,
        lastFetchPosition: position,
      ));
    } catch (_) {
      // Leave the current set in place on network error.
    }
  }

  List<PostPoint> _filterToDisc(List<PostPoint> points, Position centre) =>
      points
          .where(
            (p) =>
                Geolocator.distanceBetween(
                  centre.latitude, centre.longitude,
                  p.lat, p.lng,
                ) <=
                kReadableRadiusMetres,
          )
          .toList();

  Future<void> refreshScores() async {
    final position = state.lastFetchPosition;
    final since = state.statsSnapshotAt ?? state.snapshotAt;
    if (position == null || since == null) return;

    final filter = ref.read(filterProvider);
    try {
      final result = await ref.read(pointsApiProvider).getPointsStats(
            lat: position.latitude,
            lng: position.longitude,
            since: since,
            filter: filter,
          );

      final scoreMap = {for (final s in result.stats) s.id: s.score};
      final updated = state.points.map((p) {
        final score = scoreMap[p.id];
        if (score == null) return p;
        return PostPoint(
          id: p.id,
          lat: p.lat,
          lng: p.lng,
          cell: p.cell,
          score: score,
          publishedAt: p.publishedAt,
          visibility: p.visibility,
          isFriend: p.isFriend,
          isOwn: p.isOwn,
          postType: p.postType,
          imageUrl: p.imageUrl,
        );
      }).toList();

      _set(state.copyWith(points: updated, statsSnapshotAt: result.snapshotAt));
    } catch (_) {
      // Leave scores in place on network error.
    }
  }

  void _set(PointsState next) {
    if (!_disposed) state = next;
  }
}

final pointsProvider =
    NotifierProvider<PointsNotifier, PointsState>(PointsNotifier.new, name: 'points');
