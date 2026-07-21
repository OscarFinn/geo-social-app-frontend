import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/map_scene_renderer.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

// ── Recording fake ────────────────────────────────────────────────────────────

class _RecordingGeoJsonSink implements GeoJsonSink {
  final calls = <(String, Map<String, dynamic>)>[];

  @override
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc) async {
    calls.add((sourceId, fc));
  }
}

// ── Data helpers ──────────────────────────────────────────────────────────────

NearPoint _pp(String id) => NearPoint(
  id: id,
  lat: 51.5,
  lng: -0.1,
  score: 0,
  publishedAt: DateTime.utc(2026),
  visibility: Visibility.public,
  isFriend: false,
  isOwn: false,
  postType: PostType.textOnly,
);

MarkerCluster _mc(
  String id, {
  int count = 1,
  double radiusMetres = 200,
  double spread = 0,
  List<({double lat, double lng})> hull = const [],
  ({double lat, double lng}) centroid = const (lat: 51.5, lng: -0.1),
}) => MarkerCluster(
  seed: _pp(id),
  count: count,
  radiusMetres: radiusMetres,
  spread: spread,
  memberIds: [id],
  hull: hull,
  centroid: centroid,
);

// A triangle (non-collinear, so a real hull) around the fixed seed lat/lng
// used throughout this file — CCW order matches what `convexHull` would
// return, though these renderer tests exercise the plumbing, not geometry.
const _kTriangleHull = [
  (lat: 51.5, lng: -0.1),
  (lat: 51.6, lng: -0.1),
  (lat: 51.6, lng: 0.0),
];

// Explicit lat/lng — no H3 FFI needed.
FarCell _dc(String cellId) => FarCell(
  cellId: cellId,
  pulse: 3,
  patina: 0,
  friendIds: const [],
  lat: 51.5,
  lng: -0.1,
);

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  group('MapSceneRenderer', () {
    test(
      'identical scene applied twice → zero sink calls on second apply',
      () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        final scene = MapScene(clusters: [_mc('a')], far: [_dc('d1')]);
        await renderer.apply(scene);
        sink.calls.clear();

        await renderer.apply(scene); // same instance
        expect(sink.calls, isEmpty);
      },
    );

    test(
      'structurally equal new list instances → zero calls on second apply',
      () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(clusters: [_mc('a', count: 2, spread: 30.0)]),
        );
        sink.calls.clear();

        await renderer.apply(
          MapScene(clusters: [_mc('a', count: 2, spread: 30.0)]),
        );
        expect(sink.calls, isEmpty);
      },
    );

    test(
      'one changed cluster → only the cluster-related sources re-sent '
      '(clusters-source and its paired hull source, not far)',
      () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        final far = [_dc('d1')];

        await renderer.apply(MapScene(clusters: [_mc('a')], far: far));
        sink.calls.clear();

        await renderer.apply(MapScene(clusters: [_mc('b')], far: far));

        expect(sink.calls, hasLength(2));
        expect(sink.calls.first.$1, kClustersSource);
        expect(sink.calls.last.$1, kClusterHullSource);
      },
    );

    test('empty scene applied to empty renderer → zero calls', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(MapScene.empty);
      expect(sink.calls, isEmpty);
    });

    test(
      're-applying identical clusters → zero sends on second apply',
      () async {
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
      },
    );

    test('standalone cluster feature carries postType property', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(
        MapScene(clusters: [_mc('a', count: 1, spread: 100)], centerLat: 51.5),
      );

      final features = (sink.calls.first.$2['features'] as List)
          .cast<Map<String, dynamic>>();
      final props = features.first['properties'] as Map<String, dynamic>;
      expect(props['postType'], 'text_only');
      expect(props.containsKey('count'), isFalse);
    });

    test(
      'features are emitted in scene order untouched — paint order is the '
      'array order (near first), not a sort key',
      () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(
            clusters: [_mc('near'), _mc('far')],
            centerLat: 51.5,
          ),
        );

        final features = (sink.calls.first.$2['features'] as List)
            .cast<Map<String, dynamic>>();
        expect([for (final f in features) f['id']], ['near', 'far']);
        expect(
          features.every((f) => !(f['properties'] as Map).containsKey('sk')),
          isTrue,
        );
      },
    );

    test('cluster feature contains coverPx but not radius', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(
        MapScene(clusters: [_mc('a', count: 2, spread: 200)], centerLat: 51.5),
      );

      // clusters-source plus its paired (here empty) cluster-hull-source.
      expect(sink.calls, hasLength(2));
      final features = (sink.calls.first.$2['features'] as List)
          .cast<Map<String, dynamic>>();
      final props = features.first['properties'] as Map<String, dynamic>;
      expect(props.containsKey('coverPx'), isTrue);
      expect(props.containsKey('radius'), isFalse);
    });

    group('ghost clusters', () {
      test(
        'ghostClusters set → ghost-clusters-source receives the same feature '
        'shape as a live cluster',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(
            MapScene(ghostClusters: [_mc('g1', spread: 40)], centerLat: 51.5),
          );

          final call = sink.calls.singleWhere(
            (c) => c.$1 == kGhostClustersSource,
          );
          final features = (call.$2['features'] as List)
              .cast<Map<String, dynamic>>();
          expect(features, hasLength(1));
          expect(features.first['id'], 'g1');
          expect(
            (features.first['properties'] as Map).containsKey('coverPx'),
            isTrue,
          );
        },
      );

      test(
        'a scene with only live clusters does not touch the ghost source '
        'or its paired ghost hull source',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(MapScene(clusters: [_mc('a')]));

          expect(
            sink.calls.where((c) => c.$1 == kGhostClustersSource),
            isEmpty,
          );
          expect(
            sink.calls.where((c) => c.$1 == kGhostClusterHullSource),
            isEmpty,
          );
        },
      );

      test(
        'changing only ghostClusters does not re-send the live clusters '
        'source (only the ghost source and its paired ghost hull source)',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(
            MapScene(clusters: [_mc('a')], ghostClusters: [_mc('g1')]),
          );
          sink.calls.clear();

          await renderer.apply(
            MapScene(clusters: [_mc('a')], ghostClusters: [_mc('g2')]),
          );

          expect(sink.calls, hasLength(2));
          expect(sink.calls.first.$1, kGhostClustersSource);
          expect(sink.calls.last.$1, kGhostClusterHullSource);
        },
      );

      test(
        'ghost clusters cleared between applies → ghost source reset to empty',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(MapScene(ghostClusters: [_mc('g1')]));
          sink.calls.clear();

          await renderer.apply(const MapScene());

          final call = sink.calls.singleWhere(
            (c) => c.$1 == kGhostClustersSource,
          );
          expect(call.$2['features'], isEmpty);
        },
      );
    });

    group('cluster hulls', () {
      test(
        'a hulled live cluster → cluster-hull-source carries its hull '
        'feature, keyed the same as clusterHullFeature',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          final c = _mc('a', hull: _kTriangleHull);
          await renderer.apply(MapScene(clusters: [c], centerLat: 51.5));

          final call = sink.calls.singleWhere(
            (call) => call.$1 == kClusterHullSource,
          );
          final features = (call.$2['features'] as List)
              .cast<Map<String, dynamic>>();
          expect(features, [clusterHullFeature(c)]);
        },
      );

      test(
        'a cell with no hull is left out of cluster-hull-source entirely',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(
            MapScene(clusters: [_mc('a', hull: const [])], centerLat: 51.5),
          );

          final call = sink.calls.singleWhere(
            (call) => call.$1 == kClusterHullSource,
          );
          expect(call.$2['features'], isEmpty);
        },
      );

      test(
        'a hulled ghost cluster → ghost-cluster-hull-source carries its hull '
        'feature with no highlight state (ghosts carry none)',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          final g = _mc('g1', hull: _kTriangleHull);
          await renderer.apply(MapScene(ghostClusters: [g], centerLat: 51.5));

          final call = sink.calls.singleWhere(
            (call) => call.$1 == kGhostClusterHullSource,
          );
          final features = (call.$2['features'] as List)
              .cast<Map<String, dynamic>>();
          expect(features, [clusterHullFeature(g)]);
        },
      );
    });

    group('pin capture', () {
      test(
        'pinLat/pinLng set → pin-source receives a point feature there',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(MapScene(pinLat: 51.5, pinLng: -0.1));

          final call = sink.calls.singleWhere((c) => c.$1 == kPinSource);
          final features = (call.$2['features'] as List)
              .cast<Map<String, dynamic>>();
          expect(features, hasLength(1));
          expect(features.first['geometry']['coordinates'], [-0.1, 51.5]);
        },
      );

      test(
        'pinAnchorLat/Lng set → pin-radius-source receives a feature there',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(
            MapScene(pinAnchorLat: 51.5, pinAnchorLng: -0.1),
          );

          final call = sink.calls.singleWhere((c) => c.$1 == kPinRadiusSource);
          final features = (call.$2['features'] as List)
              .cast<Map<String, dynamic>>();
          expect(features, hasLength(1));
          expect(features.first['geometry']['coordinates'], [-0.1, 51.5]);
        },
      );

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

        await renderer.apply(
          MapScene(
            pinLat: 51.5,
            pinLng: -0.1,
            pinAnchorLat: 51.5,
            pinAnchorLng: -0.1,
          ),
        );
        sink.calls.clear();

        await renderer.apply(
          MapScene(
            pinLat: 51.5,
            pinLng: -0.1,
            pinAnchorLat: 51.5,
            pinAnchorLng: -0.1,
          ),
        );
        expect(sink.calls, isEmpty);
      });

      test(
        'pin dragged (lat/lng changes, anchor fixed) → only pin-source re-sent',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(
            MapScene(
              pinLat: 51.5,
              pinLng: -0.1,
              pinAnchorLat: 51.5,
              pinAnchorLng: -0.1,
            ),
          );
          sink.calls.clear();

          await renderer.apply(
            MapScene(
              pinLat: 51.5001,
              pinLng: -0.1,
              pinAnchorLat: 51.5,
              pinAnchorLng: -0.1,
            ),
          );

          expect(sink.calls, hasLength(1));
          expect(sink.calls.first.$1, kPinSource);
        },
      );

      test(
        'pin cleared (capture exits) → both pin sources reset to empty',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(
            MapScene(
              pinLat: 51.5,
              pinLng: -0.1,
              pinAnchorLat: 51.5,
              pinAnchorLng: -0.1,
            ),
          );
          sink.calls.clear();

          await renderer.apply(const MapScene());

          final pinCall = sink.calls.singleWhere((c) => c.$1 == kPinSource);
          final radiusCall = sink.calls.singleWhere(
            (c) => c.$1 == kPinRadiusSource,
          );
          expect(pinCall.$2['features'], isEmpty);
          expect(radiusCall.$2['features'], isEmpty);
        },
      );
    });
  });
}
