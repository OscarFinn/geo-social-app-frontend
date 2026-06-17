import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/clustering/marker_cluster.dart';
import 'package:geo_social/map_render/map_scene.dart';
import 'package:geo_social/map_render/map_scene_renderer.dart';
import 'package:geo_social/map_render/map_sources.dart';
import 'package:geo_social/models/discovery_cell.dart';
import 'package:geo_social/models/post.dart';
import 'package:geo_social/models/post_point.dart';
import 'package:geo_social/models/post_type.dart';
import 'package:geo_social/models/visibility.dart';

// ── Recording fake ────────────────────────────────────────────────────────────

class _RecordingGeoJsonSink implements GeoJsonSink {
  final calls = <(String, Map<String, dynamic>)>[];

  @override
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc) async {
    calls.add((sourceId, fc));
  }
}

// ── Data helpers ──────────────────────────────────────────────────────────────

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

MarkerCluster _mc(String id,
        {int count = 1, double radiusMetres = 200, double spread = 0}) =>
    MarkerCluster(
        seed: _pp(id),
        count: count,
        radiusMetres: radiusMetres,
        spread: spread,
        memberIds: [id]);

// Explicit lat/lng — no H3 FFI needed.
DiscoveryCell _dc(String cellId) =>
    DiscoveryCell(cellId: cellId, postCount: 3, friendCount: 0, lat: 51.5, lng: -0.1);

Post _post(String id) => Post(
      id: id,
      userId: 'u1',
      username: 'u',
      body: 'b',
      lat: 51.5,
      lng: -0.1,
      postType: PostType.textOnly,
      visibility: Visibility.public,
      pinnedAt: DateTime.utc(2026),
      isFriend: false,
    );

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  group('MapSceneRenderer', () {
    test('identical scene applied twice → zero sink calls on second apply', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      final scene = MapScene(clusters: [_mc('a')], discovery: [_dc('d1')]);
      await renderer.apply(scene);
      sink.calls.clear();

      await renderer.apply(scene); // same instance
      expect(sink.calls, isEmpty);
    });

    test('structurally equal new list instances → zero calls on second apply', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(MapScene(clusters: [_mc('a', count: 2, spread: 30.0)]));
      sink.calls.clear();

      await renderer.apply(MapScene(clusters: [_mc('a', count: 2, spread: 30.0)]));
      expect(sink.calls, isEmpty);
    });

    test('browse→profile: clusters and discovery sources cleared, feed source set', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      final browseScene = MapScene(
        clusters: [_mc('a')],
        discovery: [_dc('d1')],
        centerLat: 51.5,
      );
      await renderer.apply(browseScene);
      sink.calls.clear();

      final profileScene = MapScene(feedPins: [_post('p1')]);
      await renderer.apply(profileScene);

      final sourcesSent = sink.calls.map((c) => c.$1).toSet();
      expect(sourcesSent, containsAll([kClustersSource, kDiscoverySource, kFeedSource]));
    });

    test('one changed cluster → only clusters-source re-sent', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      final discovery = [_dc('d1')];
      final feed = [_post('p1')];

      await renderer.apply(MapScene(clusters: [_mc('a')], discovery: discovery, feedPins: feed));
      sink.calls.clear();

      await renderer.apply(MapScene(clusters: [_mc('b')], discovery: discovery, feedPins: feed));

      expect(sink.calls, hasLength(1));
      expect(sink.calls.first.$1, kClustersSource);
    });

    test('activePostId change → only feed-source re-sent', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      final posts = [_post('p1'), _post('p2')];
      await renderer.apply(MapScene(feedPins: posts, activePostId: 'p1'));
      sink.calls.clear();

      await renderer.apply(MapScene(feedPins: posts, activePostId: 'p2'));

      expect(sink.calls, hasLength(1));
      expect(sink.calls.first.$1, kFeedSource);
    });

    test('empty scene applied to empty renderer → zero calls', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(MapScene.empty);
      expect(sink.calls, isEmpty);
    });

    test('re-applying identical clusters → zero sends on second apply', () async {
      // The structural diff (clustersSame) short-circuits on equal clusters:
      // same seed/count/radiusMetres → identical feature payload → no send.
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      final clusters = [_mc('a', count: 3, spread: 25.0), _mc('b')];

      // First apply (simulates bin N).
      await renderer.apply(MapScene(clusters: clusters, centerLat: 51.5));
      sink.calls.clear();

      // Second apply (simulates bin N+1) — same clusters, same centerLat.
      await renderer.apply(MapScene(clusters: clusters, centerLat: 51.5));
      expect(sink.calls, isEmpty);
    });

    test('standalone cluster feature carries postType property', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(MapScene(
        clusters: [_mc('a', count: 1, spread: 100)],
        centerLat: 51.5,
      ));

      final features =
          (sink.calls.first.$2['features'] as List).cast<Map<String, dynamic>>();
      final props = features.first['properties'] as Map<String, dynamic>;
      expect(props['postType'], 'text_only');
      expect(props.containsKey('count'), isFalse);
    });

    test('cluster feature contains coverPx but not radius', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(MapScene(
        clusters: [_mc('a', count: 2, spread: 200)],
        centerLat: 51.5,
      ));

      expect(sink.calls, hasLength(1));
      final features =
          (sink.calls.first.$2['features'] as List).cast<Map<String, dynamic>>();
      final props = features.first['properties'] as Map<String, dynamic>;
      expect(props.containsKey('coverPx'), isTrue);
      expect(props.containsKey('radius'), isFalse);
    });

    group('pin capture', () {
      test('pinLat/pinLng set → pin-source receives a point feature there', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(MapScene(pinLat: 51.5, pinLng: -0.1));

        final call = sink.calls.singleWhere((c) => c.$1 == kPinSource);
        final features = (call.$2['features'] as List).cast<Map<String, dynamic>>();
        expect(features, hasLength(1));
        expect(features.first['geometry']['coordinates'], [-0.1, 51.5]);
      });

      test('pinAnchorLat/Lng set → pin-radius-source receives a feature there', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(MapScene(pinAnchorLat: 51.5, pinAnchorLng: -0.1));

        final call = sink.calls.singleWhere((c) => c.$1 == kPinRadiusSource);
        final features = (call.$2['features'] as List).cast<Map<String, dynamic>>();
        expect(features, hasLength(1));
        expect(features.first['geometry']['coordinates'], [-0.1, 51.5]);
      });

      test('no pin in scene → no pin sources sent', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(const MapScene());

        expect(sink.calls.where((c) => c.$1 == kPinSource), isEmpty);
        expect(sink.calls.where((c) => c.$1 == kPinRadiusSource), isEmpty);
      });

      test('pin position unchanged between applies → no re-send', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(MapScene(pinLat: 51.5, pinLng: -0.1, pinAnchorLat: 51.5, pinAnchorLng: -0.1));
        sink.calls.clear();

        await renderer.apply(MapScene(pinLat: 51.5, pinLng: -0.1, pinAnchorLat: 51.5, pinAnchorLng: -0.1));
        expect(sink.calls, isEmpty);
      });

      test('pin dragged (lat/lng changes, anchor fixed) → only pin-source re-sent', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(MapScene(pinLat: 51.5, pinLng: -0.1, pinAnchorLat: 51.5, pinAnchorLng: -0.1));
        sink.calls.clear();

        await renderer.apply(MapScene(pinLat: 51.5001, pinLng: -0.1, pinAnchorLat: 51.5, pinAnchorLng: -0.1));

        expect(sink.calls, hasLength(1));
        expect(sink.calls.first.$1, kPinSource);
      });

      test('pin cleared (capture exits) → both pin sources reset to empty', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(MapScene(pinLat: 51.5, pinLng: -0.1, pinAnchorLat: 51.5, pinAnchorLng: -0.1));
        sink.calls.clear();

        await renderer.apply(const MapScene());

        final pinCall = sink.calls.singleWhere((c) => c.$1 == kPinSource);
        final radiusCall = sink.calls.singleWhere((c) => c.$1 == kPinRadiusSource);
        expect(pinCall.$2['features'], isEmpty);
        expect(radiusCall.$2['features'], isEmpty);
      });
    });
  });
}
