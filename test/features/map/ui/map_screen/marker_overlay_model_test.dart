import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay_model.dart';

Future<ui.Image> _tinyImage() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder);
  final picture = recorder.endRecording();
  return picture.toImage(1, 1);
}

SceneMarker _marker(
  String id, {
  double seedLat = 0,
  double seedLng = 0,
  double centroidLat = 0,
  double centroidLng = 0,
  MarkerForm form = const PhotoMarker(),
}) => SceneMarker(
  id: id,
  centroidLat: centroidLat,
  centroidLng: centroidLng,
  seedLat: seedLat,
  seedLng: seedLng,
  form: form,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('markerOverlayModelFor', () {
    test('an empty scene builds an empty model', () {
      final model = markerOverlayModelFor(MapScene.empty);

      expect(model.points, isEmpty);
      expect(model.entries, isEmpty);
      expect(model.previewImages, isEmpty);
    });

    test('one marker becomes two lng/lat pairs: seed, then centroid', () {
      final scene = MapScene(
        markers: [
          _marker(
            'a',
            seedLat: 51.5,
            seedLng: -0.1,
            centroidLat: 9,
            centroidLng: 8,
          ),
        ],
      );

      final model = markerOverlayModelFor(scene);

      // Engine convention: flat lng, then lat -- seed pair first, centroid
      // pair second.
      expect(model.points, equals([-0.1, 51.5, 8, 9]));
    });

    test('every marker in scene order gets its own two pairs in that order', () {
      final scene = MapScene(
        markers: [
          _marker('a', seedLat: 1, seedLng: 2, centroidLat: 3, centroidLng: 4),
          _marker(
            'b',
            seedLat: 5,
            seedLng: 6,
            centroidLat: 7,
            centroidLng: 8,
          ),
        ],
      );

      final model = markerOverlayModelFor(scene);

      expect(model.points, equals([2, 1, 4, 3, 6, 5, 8, 7]));
    });

    test('entries carry the seed id in scene order', () {
      final scene = MapScene(
        markers: [_marker('a'), _marker('b'), _marker('c')],
      );

      final model = markerOverlayModelFor(scene);

      expect(model.entries.map((e) => e.id), ['a', 'b', 'c']);
    });

    test(
      "each entry's seedIdx/centroidIdx address that marker's own pairs in "
      'points, by construction -- not just by coincidence of order',
      () {
        final scene = MapScene(
          markers: [
            _marker(
              'a',
              seedLat: 10,
              seedLng: 20,
              centroidLat: 11,
              centroidLng: 21,
            ),
            _marker(
              'b',
              seedLat: 30,
              seedLng: 40,
              centroidLat: 31,
              centroidLng: 41,
            ),
          ],
        );

        final model = markerOverlayModelFor(scene);

        for (final entry in model.entries) {
          final want = scene.markers.firstWhere((m) => m.id == entry.id);

          final seedLngIdx = entry.seedIdx * 2;
          expect(model.points[seedLngIdx], want.seedLng);
          expect(model.points[seedLngIdx + 1], want.seedLat);

          final centroidLngIdx = entry.centroidIdx * 2;
          expect(model.points[centroidLngIdx], want.centroidLng);
          expect(model.points[centroidLngIdx + 1], want.centroidLat);
        }
      },
    );

    test('seedIdx/centroidIdx values are 0/1, 2/3, 4/5, ... in scene order', () {
      final scene = MapScene(
        markers: [_marker('a'), _marker('b'), _marker('c')],
      );

      final model = markerOverlayModelFor(scene);

      expect(model.entries.map((e) => e.seedIdx), [0, 2, 4]);
      expect(model.entries.map((e) => e.centroidIdx), [1, 3, 5]);
    });

    test('each entry carries its marker\'s form', () {
      final scene = MapScene(
        markers: [
          _marker('a', form: const PhotoMarker()),
          _marker('b', form: const TextMarker()),
          _marker('c', form: const TextMarker()),
        ],
      );

      final model = markerOverlayModelFor(scene);

      expect(model.entries.map((e) => e.form), [
        const PhotoMarker(),
        const TextMarker(),
        const TextMarker(),
      ]);
    });

    test('previewImages passes through from the scene unchanged', () async {
      final images = {'a': await _tinyImage()};
      final scene = MapScene(
        markers: [_marker('a', form: const PhotoMarker())],
        previewImages: images,
      );

      final model = markerOverlayModelFor(scene);

      expect(model.previewImages, same(images));
    });
  });
}
