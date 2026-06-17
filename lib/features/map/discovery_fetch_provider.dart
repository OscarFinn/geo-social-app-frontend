import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../posts/posts_api.dart' as posts_api;
import 'package:geo_social/core/models/discovery_cell.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/core/location/location_provider.dart';
import './detail_points_provider.dart' show kMovementThresholdMetres, kNonOverlapDistanceMetres;

// ── State ─────────────────────────────────────────────────────────────────────

class DiscoveryState {
  const DiscoveryState({
    this.clusters = const [],
    this.lastFetchPosition,
    this.isLoading = false,
  });

  final List<DiscoveryCell> clusters;
  final Position? lastFetchPosition;
  final bool isLoading;

  DiscoveryState copyWith({
    List<DiscoveryCell>? clusters,
    Position? lastFetchPosition,
    bool? isLoading,
  }) =>
      DiscoveryState(
        clusters: clusters ?? this.clusters,
        lastFetchPosition: lastFetchPosition ?? this.lastFetchPosition,
        isLoading: isLoading ?? this.isLoading,
      );
}

// ── API abstraction ───────────────────────────────────────────────────────────

abstract class DiscoveryApi {
  Future<({List<DiscoveryCell> clusters, DateTime snapshotAt})> getDiscovery({
    required double lat,
    required double lng,
    required FilterState filter,
  });

  Future<({List<DiscoveryCell> changed, List<String> removedCellIds, DateTime snapshotAt})>
      getDiscoveryChanged({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    required FilterState filter,
  });
}

class _HttpDiscoveryApi implements DiscoveryApi {
  @override
  Future<({List<DiscoveryCell> clusters, DateTime snapshotAt})> getDiscovery({
    required double lat,
    required double lng,
    required FilterState filter,
  }) =>
      posts_api.getDiscovery(
        lat: lat,
        lng: lng,
        from: filter.from,
        months: filter.months,
      );

  @override
  Future<({List<DiscoveryCell> changed, List<String> removedCellIds, DateTime snapshotAt})>
      getDiscoveryChanged({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    required FilterState filter,
  }) =>
          posts_api.getDiscoveryChanged(
            lat: lat,
            lng: lng,
            prevLat: prevLat,
            prevLng: prevLng,
            since: since,
            from: filter.from,
            months: filter.months,
          );
}

final discoveryApiProvider = Provider<DiscoveryApi>((ref) => _HttpDiscoveryApi(), name: 'discoveryApi');

// ── Notifier ──────────────────────────────────────────────────────────────────

class DiscoveryNotifier extends Notifier<DiscoveryState> {
  bool _disposed = false;
  // Delta-fetch protocol cursor — private so advancing it never triggers emission.
  // Assumes non-autoDispose and build() watching nothing; if either changes, move with it.
  DateTime? _snapshotAt;

  @override
  DiscoveryState build() {
    ref.onDispose(() => _disposed = true);

    ref.listen(locationProvider, (_, next) {
      next.whenData(_onPosition);
    });

    ref.listen(filterProvider, (prev, next) {
      if (prev == next) return;
      final position = ref.read(locationProvider).value;
      if (position != null) _fullFetch(position);
    });

    return const DiscoveryState(isLoading: true);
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
    } else if (dist > kMovementThresholdMetres) {
      _deltaFetch(position, lastFetch);
    }
  }

  Future<void> _fullFetch(Position position) async {
    final filter = ref.read(filterProvider);
    _set(state.copyWith(isLoading: true));
    try {
      final result = await ref.read(discoveryApiProvider).getDiscovery(
            lat: position.latitude,
            lng: position.longitude,
            filter: filter,
          );
      _snapshotAt = result.snapshotAt;
      _set(DiscoveryState(
        clusters: result.clusters,
        lastFetchPosition: position,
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
      final result = await ref.read(discoveryApiProvider).getDiscoveryChanged(
            lat: position.latitude,
            lng: position.longitude,
            prevLat: prevPosition.latitude,
            prevLng: prevPosition.longitude,
            since: snapshot,
            filter: filter,
          );

      _snapshotAt = result.snapshotAt;

      if (result.changed.isEmpty && result.removedCellIds.isEmpty) return;

      final byId = {for (final c in state.clusters) c.cellId: c};
      for (final c in result.changed) {
        byId[c.cellId] = c;
      }
      for (final id in result.removedCellIds) {
        byId.remove(id);
      }

      _set(DiscoveryState(
        clusters: byId.values.where((c) => c.postCount > 0).toList(),
        lastFetchPosition: position,
      ));
    } catch (_) {
      // Leave the current set in place on network error.
    }
  }

  void _set(DiscoveryState next) {
    if (!_disposed) state = next;
  }
}

final discoveryFetchProvider =
    NotifierProvider<DiscoveryNotifier, DiscoveryState>(DiscoveryNotifier.new, name: 'discoveryFetch');
