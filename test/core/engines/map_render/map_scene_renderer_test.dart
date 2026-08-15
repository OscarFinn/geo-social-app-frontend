import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart';
import 'package:geo_social/core/engines/map_render/hull_rings.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/map_scene_renderer.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

// ── Recording fake ────────────────────────────────────────────────────────────

class _RecordingGeoJsonSink implements GeoJsonSink {
  final calls = <(String, Map<String, dynamic>)>[];
  final imageCalls = <(String, Uint8List)>[];

  // Append-only log shared by both call kinds, in call order — the only way
  // to prove an addImage lands before the setGeoJson referencing it, since
  // that ordering spans the two separate lists above.
  final order = <String>[];

  @override
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc) async {
    calls.add((sourceId, fc));
    order.add('geojson:$sourceId');
  }

  @override
  Future<void> addImage(String name, Uint8List bytes) async {
    imageCalls.add((name, bytes));
    order.add('image:$name');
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

// Explicit lat/lng/boundary — no H3 FFI needed.
final _kFixtureBoundary = Float64List.fromList(const [
  51.6,
  -0.1,
  51.55,
  -0.02,
  51.45,
  -0.02,
  51.4,
  -0.1,
  51.45,
  -0.18,
  51.55,
  -0.18,
]);

SceneMarker _marker(
  String id, {
  ({double lat, double lng}) centroid = const (lat: 51.5, lng: -0.1),
  ({double lat, double lng}) seed = const (lat: 51.5, lng: -0.1),
  required MarkerForm form,
  bool offscreen = false,
}) => SceneMarker(
  id: id,
  centroidLat: centroid.lat,
  centroidLng: centroid.lng,
  seedLat: seed.lat,
  seedLng: seed.lng,
  form: form,
  offscreen: offscreen,
);

FarCell _dc(String cellId) => FarCell(
  cellId: cellId,
  pulse: 3,
  patina: 0,
  friendIds: const [],
  lat: 51.5,
  lng: -0.1,
  boundary: _kFixtureBoundary,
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

    test('one changed cluster → only the cluster-related sources re-sent '
        '(clusters-source and its paired hull source, not far)', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      final far = [_dc('d1')];

      await renderer.apply(MapScene(clusters: [_mc('a')], far: far));
      sink.calls.clear();

      await renderer.apply(MapScene(clusters: [_mc('b')], far: far));

      // clustersChanged fans out to every source derived from clusters
      // (circle/label, hull, marker cards + their dots) — never far.
      expect(
        sink.calls.map((c) => c.$1),
        unorderedEquals([kClustersSource, kClusterHullSource, kMarkerSource]),
      );
    });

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

    test(
      'standalone cluster feature carries neither count nor postType',
      () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a', count: 1, spread: 100)],
            centerLat: 51.5,
          ),
        );

        final features = (sink.calls.first.$2['features'] as List)
            .cast<Map<String, dynamic>>();
        final props = features.first['properties'] as Map<String, dynamic>;
        expect(props.containsKey('postType'), isFalse);
        expect(props.containsKey('count'), isFalse);
      },
    );

    test('features are emitted in scene order untouched — paint order is the '
        'array order (near first), not a sort key', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(
        MapScene(clusters: [_mc('near'), _mc('far')], centerLat: 51.5),
      );

      final features = (sink.calls.first.$2['features'] as List)
          .cast<Map<String, dynamic>>();
      expect([for (final f in features) f['id']], ['near', 'far']);
      expect(
        features.every((f) => !(f['properties'] as Map).containsKey('sk')),
        isTrue,
      );
    });

    test('cluster feature contains coverPx but not radius', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(
        MapScene(clusters: [_mc('a', count: 2, spread: 200)], centerLat: 51.5),
      );

      final clustersCall = sink.calls.singleWhere(
        (c) => c.$1 == kClustersSource,
      );
      final features = (clustersCall.$2['features'] as List)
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

      test('a scene with only live clusters does not touch the ghost source '
          'or its paired ghost hull source', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(MapScene(clusters: [_mc('a')]));

        expect(sink.calls.where((c) => c.$1 == kGhostClustersSource), isEmpty);
        expect(
          sink.calls.where((c) => c.$1 == kGhostClusterHullSource),
          isEmpty,
        );
      });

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
      test('a hulled live cluster → cluster-hull-source carries its hull '
          'feature, keyed the same as clusterHullFeature', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        final c = _mc('a', hull: _kTriangleHull);
        await renderer.apply(MapScene(clusters: [c], centerLat: 51.5));

        final call = sink.calls.singleWhere(
          (call) => call.$1 == kClusterHullSource,
        );
        final features = (call.$2['features'] as List)
            .cast<Map<String, dynamic>>();
        expect(features, [
          clusterHullFeature(
            c,
            outerColor: renderer.hullRingOuterColor,
            innerColor: renderer.hullRingInnerColor,
            spanBands: renderer.hullRingSpanBands,
          ),
          ...clusterHullRingFeatures(
            c,
            stepFraction: kDefaultHullRingStepFraction,
            outerColor: renderer.hullRingOuterColor,
            innerColor: renderer.hullRingInnerColor,
            spanBands: renderer.hullRingSpanBands,
          ),
        ]);
      });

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
          expect(features, [
            clusterHullFeature(
              g,
              outerColor: renderer.hullRingOuterColor,
              innerColor: renderer.hullRingInnerColor,
              spanBands: renderer.hullRingSpanBands,
            ),
          ]);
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

    group('marker cards / dot', () {
      test(
        'a cluster with no marker in the scene gets neither dot nor card',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(MapScene(clusters: [_mc('a')]));

          final markerCall = sink.calls.singleWhere(
            (c) => c.$1 == kMarkerSource,
          );
          expect(markerCall.$2['features'], isEmpty);
        },
      );

      test('a cluster holding a preview slot gets a card feature naming its '
          'slot, plus its dot', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const PhotoMarker(2))],
          ),
        );

        final markerCall = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
        final markerFeatures = (markerCall.$2['features'] as List)
            .cast<Map<String, dynamic>>();
        expect(markerFeatures, hasLength(2));
        expect(markerFeatures[0]['properties']['part'], 'card');
        expect(markerFeatures[0]['properties']['iconImage'], 'preview-2');
        expect(markerFeatures[1]['properties']['part'], 'dot');
        expect(markerFeatures[1]['id'], 'a');
      });

      test('a photo-only marker change (clusters unchanged) republishes only '
          'the marker source', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);
        final clusters = [_mc('a')];

        await renderer.apply(
          MapScene(
            clusters: clusters,
            markers: [_marker('a', form: const PhotoMarker(0))],
          ),
        );
        sink.calls.clear();

        await renderer.apply(
          MapScene(
            clusters: clusters,
            markers: [_marker('a', form: const PhotoMarker(1))],
          ),
        );

        expect(sink.calls.map((c) => c.$1).toList(), [kMarkerSource]);
      });

      test('card features are emitted in marker-list order, forms interleaved '
          'rather than grouped by form', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a'), _mc('b'), _mc('c')],
            markers: [
              _marker('a', form: const PhotoMarker(0)),
              _marker('b', form: const TextMarker(9)),
              _marker('c', form: const PhotoMarker(1)),
            ],
          ),
        );

        final markerCall = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
        final markerFeatures = (markerCall.$2['features'] as List)
            .cast<Map<String, dynamic>>();
        final cardFeatures = markerFeatures.where(
          (f) => f['properties']['part'] == 'card',
        );
        expect([for (final f in cardFeatures) f['id']], ['a', 'b', 'c']);
      });

      test('one card and one dot per marker, card-then-dot in marker-list '
          'order', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a'), _mc('b')],
            markers: [
              _marker('a', form: const PhotoMarker(0)),
              _marker('b', form: const TextMarker(9)),
            ],
          ),
        );

        final markerCall = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
        final markerFeatures = (markerCall.$2['features'] as List)
            .cast<Map<String, dynamic>>();
        expect(
          [for (final f in markerFeatures) (f['id'], f['properties']['part'])],
          [('a', 'card'), ('a', 'dot'), ('b', 'card'), ('b', 'dot')],
        );
      });

      test('unchanged clusters/markers/previewImages → no dot, '
          'card or image calls on reapply', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);
        final bytes = Uint8List.fromList([1, 2, 3]);

        final scene = MapScene(
          clusters: [_mc('a', centroid: const (lat: 51.6, lng: -0.1))],
          markers: [
            _marker(
              'a',
              centroid: const (lat: 51.6, lng: -0.1),
              form: const PhotoMarker(0),
            ),
          ],
          previewImages: {'preview-0': bytes},
        );
        await renderer.apply(scene);
        sink.calls.clear();
        sink.imageCalls.clear();

        await renderer.apply(scene); // same instance
        expect(sink.calls, isEmpty);
        expect(sink.imageCalls, isEmpty);
      });

      test('slot registration (addImage) lands before the card feature '
          'referencing it', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);
        final bytes = Uint8List.fromList([9, 9, 9]);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const PhotoMarker(0))],
            previewImages: {'preview-0': bytes},
          ),
        );

        expect(sink.imageCalls, [('preview-0', bytes)]);
        final imageIndex = sink.order.indexOf('image:preview-0');
        final featureIndex = sink.order.indexOf('geojson:$kMarkerSource');
        expect(imageIndex, greaterThanOrEqualTo(0));
        expect(featureIndex, greaterThan(imageIndex));
      });

      test('an unchanged slot image is not re-registered on reapply', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);
        final bytes = Uint8List.fromList([1]);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const PhotoMarker(0))],
            previewImages: {'preview-0': bytes},
          ),
        );
        sink.imageCalls.clear();

        // A recluster that leaves this slot's bytes at the same reference.
        await renderer.apply(
          MapScene(
            clusters: [_mc('a', count: 2)],
            markers: [_marker('a', form: const PhotoMarker(0))],
            previewImages: {'preview-0': bytes},
          ),
        );

        expect(sink.imageCalls, isEmpty);
      });

      test(
        'a changed slot image is re-registered under the same pooled name',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);
          final first = Uint8List.fromList([1]);
          final second = Uint8List.fromList([2]);

          await renderer.apply(
            MapScene(
              clusters: [_mc('a')],
              markers: [_marker('a', form: const PhotoMarker(0))],
              previewImages: {'preview-0': first},
            ),
          );
          sink.imageCalls.clear();

          await renderer.apply(
            MapScene(
              clusters: [_mc('a')],
              markers: [_marker('a', form: const PhotoMarker(0))],
              previewImages: {'preview-0': second},
            ),
          );

          expect(sink.imageCalls, [('preview-0', second)]);
        },
      );

      test('a new slot registration re-sends the marker source so placed '
          'symbols re-resolve the pooled name', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);
        final first = Uint8List.fromList([1]);
        final second = Uint8List.fromList([2]);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const PhotoMarker(0))],
            previewImages: {'preview-0': first},
          ),
        );
        sink.calls.clear();

        // Same clusters, same markers — only the registered bytes change.
        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const PhotoMarker(0))],
            previewImages: {'preview-0': second},
          ),
        );

        expect(sink.calls.map((c) => c.$1), contains(kMarkerSource));
      });

      test('marker source (cards and dots alike) resets to empty when clusters '
          'are cleared', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const PhotoMarker(0))],
          ),
        );
        sink.calls.clear();

        await renderer.apply(const MapScene());

        final markerCall = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
        expect(markerCall.$2['features'], isEmpty);
      });
    });

    group('text marker', () {
      test(
        'a cluster with no marker in the scene contributes no card feature',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(MapScene(clusters: [_mc('a')]));

          final call = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
          expect(call.$2['features'], isEmpty);
        },
      );

      test('a text-form marker with a null (loading) slot renders the '
          'skeleton frame', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const TextMarker(null))],
          ),
        );

        final call = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
        final features = (call.$2['features'] as List)
            .cast<Map<String, dynamic>>();
        expect(features, hasLength(2));
        final marker = _marker('a', form: const TextMarker(null));
        expect(features[0], cardFeature(marker));
        expect(features[1], dotFeature(marker));
      });

      test(
        'a text-form marker with a composed slot renders that slot',
        () async {
          final sink = _RecordingGeoJsonSink();
          final renderer = MapSceneRenderer(sink);

          await renderer.apply(
            MapScene(
              clusters: [_mc('a')],
              markers: [_marker('a', form: const TextMarker(4))],
            ),
          );

          final call = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
          final features = (call.$2['features'] as List)
              .cast<Map<String, dynamic>>();
          expect(features, hasLength(2));
          final marker = _marker('a', form: const TextMarker(4));
          expect(features[0], cardFeature(marker));
          expect(features[1], dotFeature(marker));
        },
      );

      test('unchanged clusters/markers → no re-send on reapply', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        final scene = MapScene(
          clusters: [_mc('a')],
          markers: [_marker('a', form: const TextMarker(4))],
        );
        await renderer.apply(scene);
        sink.calls.clear();

        await renderer.apply(scene); // same instance
        expect(sink.calls, isEmpty);
      });

      test('a seed going offscreen re-sends even though nothing else moved — '
          'the flag lives on the feature, so the source is the only way to '
          'change it', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        final clusters = [_mc('a')];
        await renderer.apply(
          MapScene(
            clusters: clusters,
            markers: [_marker('a', form: const TextMarker(4))],
          ),
        );
        sink.calls.clear();

        await renderer.apply(
          MapScene(
            clusters: clusters,
            markers: [_marker('a', form: const TextMarker(4), offscreen: true)],
          ),
        );

        final call = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
        final features = (call.$2['features'] as List)
            .cast<Map<String, dynamic>>();
        final card = features.singleWhere(
          (f) => f['properties']['part'] == 'card',
        );
        expect(card['properties']['offscreen'], isTrue);
      });

      test('a seed resolving between applies re-sends even though clusters '
          'are unchanged', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const TextMarker(null))],
          ),
        );
        sink.calls.clear();

        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const TextMarker(4))],
          ),
        );

        final call = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
        final features = (call.$2['features'] as List)
            .cast<Map<String, dynamic>>();
        final card = features.singleWhere(
          (f) => f['properties']['part'] == 'card',
        );
        expect(card['properties'], {
          'iconImage': 'preview-4',
          'part': 'card',
          'offscreen': false,
        });
      });

      test('marker source resets to empty when clusters are cleared', () async {
        final sink = _RecordingGeoJsonSink();
        final renderer = MapSceneRenderer(sink);

        await renderer.apply(
          MapScene(
            clusters: [_mc('a')],
            markers: [_marker('a', form: const TextMarker(4))],
          ),
        );
        sink.calls.clear();

        await renderer.apply(const MapScene());

        final call = sink.calls.singleWhere((c) => c.$1 == kMarkerSource);
        expect(call.$2['features'], isEmpty);
      });
    });
  });
}
