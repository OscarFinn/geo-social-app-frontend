import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../posts/posts_api.dart' as posts_api;
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/models/post_point.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/core/location/location_provider.dart';

// ── Constants ─────────────────────────────────────────────────────────────────

/// Minimum GPS movement before a delta fetch is triggered.
const kMovementThresholdMetres = 50.0;

/// If the user jumps further than this the old and new readable discs don't
/// overlap, so a full refetch is cheaper and more correct than a delta.
const kNonOverlapDistanceMetres = kDetailRadiusMetres * 2;

/// Server-enforced readable radius around the user's position.
const kDetailRadiusMetres = 500.0;

// ── State ─────────────────────────────────────────────────────────────────────

class DetailPointsState {
  const DetailPointsState({
    required this.points,
    required this.isLoading,
    this.lastFetchPosition,
  });

  const DetailPointsState.initial()
      : points = const [],
        isLoading = true,
        lastFetchPosition = null;

  final List<PostPoint> points;
  final Position? lastFetchPosition;
  final bool isLoading;

  DetailPointsState copyWith({
    List<PostPoint>? points,
    Position? lastFetchPosition,
    bool? isLoading,
  }) =>
      DetailPointsState(
        points: points ?? this.points,
        lastFetchPosition: lastFetchPosition ?? this.lastFetchPosition,
        isLoading: isLoading ?? this.isLoading,
      );
}

// ── API abstraction ───────────────────────────────────────────────────────────

abstract class DetailPointsApi {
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

class _HttpDetailPointsApi implements DetailPointsApi {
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

final detailPointsApiProvider = Provider<DetailPointsApi>((ref) => _HttpDetailPointsApi(), name: 'pointsApi');

// ── Notifier ──────────────────────────────────────────────────────────────────

class DetailPointsNotifier extends Notifier<DetailPointsState> {
  bool _disposed = false;
  DateTime? _snapshotAt;
  DateTime? _statsSnapshotAt;

  @override
  DetailPointsState build() {
    ref.onDispose(() => _disposed = true);

    ref.listen(locationProvider, (_, next) {
      next.whenData(_onPosition);
    });

    ref.listen(filterProvider, (prev, next) {
      if (prev == next) return;
      final position = ref.read(locationProvider).value;
      if (position != null) _fullFetch(position);
    });

    return const DetailPointsState.initial();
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

    if (dist > kNonOverlapDistanceMetres) {
      _fullFetch(position);
      return;
    }

    final filtered = _filterToDisc(state.points, position);

    if (dist > kMovementThresholdMetres) {
      if (!identical(filtered, state.points)) {
        _set(state.copyWith(points: filtered));
      }
      _deltaFetch(position, lastFetch);
    } else if (!identical(filtered, state.points)) {
      _set(state.copyWith(points: filtered));
    }
  }

  Future<void> _fullFetch(Position position) async {
    final filter = ref.read(filterProvider);
    _set(state.copyWith(isLoading: true));
    try {
      final result = await ref.read(detailPointsApiProvider).getPoints(
            lat: position.latitude,
            lng: position.longitude,
            filter: filter,
          );
      _snapshotAt = result.snapshotAt;
      _statsSnapshotAt = result.snapshotAt;
      _set(DetailPointsState(
        points: result.points,
        lastFetchPosition: position,
        isLoading: false,
      ));
    } catch (_) {
      _set(state.copyWith(isLoading: false));
    }
  }

  Future<void> _deltaFetch(Position position, Position prevPosition) async {
    final snapshot = _snapshotAt;
    if (snapshot == null) {
      _fullFetch(position);
      return;
    }

    final filter = ref.read(filterProvider);
    try {
      final result = await ref.read(detailPointsApiProvider).getPointsChanged(
            lat: position.latitude,
            lng: position.longitude,
            prevLat: prevPosition.latitude,
            prevLng: prevPosition.longitude,
            since: snapshot,
            filter: filter,
          );

      _snapshotAt = result.snapshotAt;

      if (result.upserts.isEmpty && result.removedIds.isEmpty) return;

      final byId = {for (final p in state.points) p.id: p};
      for (final u in result.upserts) {
        byId[u.id] = u;
      }
      for (final id in result.removedIds) {
        byId.remove(id);
      }

      _set(DetailPointsState(
        points: _filterToDisc(byId.values.toList(), position),
        lastFetchPosition: position,
        isLoading: false,
      ));
    } catch (_) {
      // Leave the current set in place on network error.
    }
  }

  List<PostPoint> _filterToDisc(List<PostPoint> points, Position centre) {
    final filtered = points
        .where(
          (p) =>
              Geolocator.distanceBetween(
                centre.latitude, centre.longitude,
                p.lat, p.lng,
              ) <=
              kDetailRadiusMetres,
        )
        .toList();
    if (filtered.length == points.length) return points;
    return filtered;
  }

  Future<void> refreshScores() async {
    final position = state.lastFetchPosition;
    final since = _statsSnapshotAt ?? _snapshotAt;
    if (position == null || since == null) return;

    final filter = ref.read(filterProvider);
    try {
      final result = await ref.read(detailPointsApiProvider).getPointsStats(
            lat: position.latitude,
            lng: position.longitude,
            since: since,
            filter: filter,
          );

      _statsSnapshotAt = result.snapshotAt;

      final scoreMap = {for (final s in result.stats) s.id: s.score};
      var changed = false;
      final updated = state.points.map((p) {
        final score = scoreMap[p.id];
        if (score == null || score == p.score) return p;
        changed = true;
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

      if (changed) _set(state.copyWith(points: updated));
    } catch (_) {
      // Leave scores in place on network error.
    }
  }

  /// Inserts a just-created post directly into the readable disc — used by
  /// the create-post landing flow. The create response is already
  /// authoritative, so this does not trigger a fetch. Merges by id (never
  /// wipe-and-replace) so a later natural fetch reconciles it instead of
  /// transiently dropping it.
  void insertOptimistic(PostPoint point) {
    final byId = {for (final p in state.points) p.id: p};
    byId[point.id] = point;
    _set(state.copyWith(points: byId.values.toList()));
  }

  void _set(DetailPointsState next) {
    if (!_disposed) state = next;
  }
}

final detailPointsProvider =
    NotifierProvider<DetailPointsNotifier, DetailPointsState>(DetailPointsNotifier.new, name: 'points');
