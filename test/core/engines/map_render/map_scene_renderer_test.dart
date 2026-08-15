import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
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

    test('empty scene applied to empty renderer → zero calls', () async {
      final sink = _RecordingGeoJsonSink();
      final renderer = MapSceneRenderer(sink);

      await renderer.apply(MapScene.empty);
      expect(sink.calls, isEmpty);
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
