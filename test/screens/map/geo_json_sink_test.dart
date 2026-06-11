import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/clustering/marker_cluster.dart';
import 'package:geo_social/models/discovery_cluster.dart';
import 'package:geo_social/models/post_point.dart';
import 'package:geo_social/models/post_type.dart';
import 'package:geo_social/models/visibility.dart';
import 'package:geo_social/screens/map/geo_json_sink.dart';
import 'package:geo_social/screens/map/marker_send_guard.dart';

// ── Recording fake ─────────────────────────────────────────────────────────────
// Implements the same diff-guard as ControllerGeoJsonSink; records the sends
// that pass the guard instead of forwarding them to a controller.

class _RecordingGeoJsonSink implements GeoJsonSink {
  int clusterSends = 0;
  int discoverySends = 0;

  List<MarkerCluster>? _lastClusters;
  List<DiscoveryCluster>? _lastDiscovery;

  @override
  Future<void> sendClusters(
    List<MarkerCluster> clusters, {
    required double absorptionR,
  }) async {
    if (clustersSame(clusters, _lastClusters)) return;
    _lastClusters = clusters;
    clusterSends++;
  }

  @override
  Future<void> sendDiscovery(List<DiscoveryCluster> clusters) async {
    if (discoverySame(clusters, _lastDiscovery)) return;
    _lastDiscovery = clusters;
    discoverySends++;
  }

  @override
  Future<void> clearAll() async {
    _lastClusters = null;
    _lastDiscovery = null;
  }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

PostPoint _pp(String id) => PostPoint(
      id: id,
      lat: 51.5,
      lng: -0.1,
      cell: 'c',
      score: 0,
      publishedAt: DateTime.utc(2026),
      visibility: Visibility.public,
      isFriend: false,
      isOwn: false,
      postType: PostType.textOnly,
    );

MarkerCluster _mc(String id, {int count = 1, double spread = 0}) =>
    MarkerCluster(seed: _pp(id), count: count, spread: spread, memberIds: [id]);

DiscoveryCluster _dc(String cellId, {int postCount = 5}) =>
    DiscoveryCluster(cellId: cellId, postCount: postCount, friendCount: 0);

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  group('GeoJsonSink diff-guard', () {
    test('identical cluster list delivered twice → one send', () async {
      final sink = _RecordingGeoJsonSink();
      final clusters = [_mc('a')];
      await sink.sendClusters(clusters, absorptionR: 100);
      await sink.sendClusters(clusters, absorptionR: 100);
      expect(sink.clusterSends, 1);
    });

    test('structurally equal but new list → one send', () async {
      final sink = _RecordingGeoJsonSink();
      await sink.sendClusters([_mc('a', count: 3, spread: 50.0)], absorptionR: 100);
      await sink.sendClusters([_mc('a', count: 3, spread: 50.0)], absorptionR: 100);
      expect(sink.clusterSends, 1);
    });

    test('changed cluster list → second send', () async {
      final sink = _RecordingGeoJsonSink();
      await sink.sendClusters([_mc('a')], absorptionR: 100);
      await sink.sendClusters([_mc('b')], absorptionR: 100);
      expect(sink.clusterSends, 2);
    });

    test('clearAll resets guard so next identical send goes through', () async {
      final sink = _RecordingGeoJsonSink();
      await sink.sendClusters([_mc('a')], absorptionR: 100);
      await sink.clearAll();
      await sink.sendClusters([_mc('a')], absorptionR: 100);
      expect(sink.clusterSends, 2);
    });

    test('identical discovery list delivered twice → one send', () async {
      final sink = _RecordingGeoJsonSink();
      final clusters = [_dc('cell1')];
      await sink.sendDiscovery(clusters);
      await sink.sendDiscovery(clusters);
      expect(sink.discoverySends, 1);
    });

    test('changed discovery list → second send', () async {
      final sink = _RecordingGeoJsonSink();
      await sink.sendDiscovery([_dc('cell1')]);
      await sink.sendDiscovery([_dc('cell2')]);
      expect(sink.discoverySends, 2);
    });
  });
}
