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
  bool offscreen = false,
}) => SceneMarker(
  id: id,
  postId: id,
  centroidLat: centroidLat,
  centroidLng: centroidLng,
  seedLat: seedLat,
  seedLng: seedLng,
  form: form,
  offscreen: offscreen,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('markerOverlayModelFor', () {
    test('an empty scene builds an empty model', () {
      final model = markerOverlayModelFor(MapScene.empty);

      expect(model.points, isEmpty);
      expect(model.entries, isEmpty);
      expect(model.photoImages, isEmpty);
      expect(model.cardBodies, isEmpty);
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

    test('photoImages passes through from the scene unchanged', () async {
      final images = {'a': await _tinyImage()};
      final scene = MapScene(
        markers: [_marker('a', form: const PhotoMarker())],
        photoImages: images,
      );

      final model = markerOverlayModelFor(scene);

      expect(model.photoImages, same(images));
    });

    test('cardBodies passes through from the scene unchanged', () {
      const bodies = {'a': 'hello world'};
      final scene = MapScene(
        markers: [_marker('a', form: const TextMarker())],
        cardBodies: bodies,
      );

      final model = markerOverlayModelFor(scene);

      expect(model.cardBodies, same(bodies));
    });

    test('no previous builds fresh, same as today', () {
      final scene = MapScene(markers: [_marker('a')]);

      final model = markerOverlayModelFor(scene, previous: null);

      expect(model.points, equals([0, 0, 0, 0]));
      expect(model.entries.map((e) => e.id), ['a']);
    });
  });

  group('markerOverlayModelFor reuse against previous', () {
    test(
      'the same markers twice reuse points and entries by reference, '
      'carrying the new photoImages',
      () async {
        final scene1 = MapScene(markers: [_marker('a'), _marker('b')]);
        final model1 = markerOverlayModelFor(scene1);
        final images = {'a': await _tinyImage()};
        final scene2 = MapScene(
          markers: [_marker('a'), _marker('b')],
          photoImages: images,
        );

        final model2 = markerOverlayModelFor(scene2, previous: model1);

        expect(identical(model2.points, model1.points), isTrue);
        expect(identical(model2.entries, model1.entries), isTrue);
        expect(model2.photoImages, same(images));
      },
    );

    test(
      "one marker's form flipped reuses points but rebuilds entries, "
      'carrying the new form and leaving the other entry value-equal',
      () {
        final scene1 = MapScene(
          markers: [
            _marker('a', form: const PhotoMarker()),
            _marker('b', form: const PhotoMarker()),
          ],
        );
        final model1 = markerOverlayModelFor(scene1);
        final scene2 = MapScene(
          markers: [
            _marker('a', form: const TextMarker()),
            _marker('b', form: const PhotoMarker()),
          ],
        );

        final model2 = markerOverlayModelFor(scene2, previous: model1);

        expect(identical(model2.points, model1.points), isTrue);
        expect(identical(model2.entries, model1.entries), isFalse);
        expect(model2.entries[0].form, const TextMarker());
        expect(model2.entries[0].id, model1.entries[0].id);
        expect(model2.entries[0].seedIdx, model1.entries[0].seedIdx);
        expect(model2.entries[0].centroidIdx, model1.entries[0].centroidIdx);
        expect(model2.entries[1].form, model1.entries[1].form);
        expect(model2.entries[1].id, model1.entries[1].id);
        expect(model2.entries[1].seedIdx, model1.entries[1].seedIdx);
        expect(model2.entries[1].centroidIdx, model1.entries[1].centroidIdx);
      },
    );

    test("one marker's coordinate changed rebuilds points and entries fully", () {
      final scene1 = MapScene(
        markers: [_marker('a', seedLat: 1, seedLng: 1)],
      );
      final model1 = markerOverlayModelFor(scene1);
      final scene2 = MapScene(
        markers: [_marker('a', seedLat: 2, seedLng: 1)],
      );

      final model2 = markerOverlayModelFor(scene2, previous: model1);

      expect(identical(model2.points, model1.points), isFalse);
      expect(identical(model2.entries, model1.entries), isFalse);
      expect(model2.points, equals([1, 2, 0, 0]));
    });

    test('a marker added rebuilds points and entries fully', () {
      final scene1 = MapScene(markers: [_marker('a')]);
      final model1 = markerOverlayModelFor(scene1);
      final scene2 = MapScene(markers: [_marker('a'), _marker('b')]);

      final model2 = markerOverlayModelFor(scene2, previous: model1);

      expect(identical(model2.points, model1.points), isFalse);
      expect(identical(model2.entries, model1.entries), isFalse);
      expect(model2.entries.map((e) => e.id), ['a', 'b']);
    });

    test('a marker removed rebuilds points and entries fully', () {
      final scene1 = MapScene(markers: [_marker('a'), _marker('b')]);
      final model1 = markerOverlayModelFor(scene1);
      final scene2 = MapScene(markers: [_marker('a')]);

      final model2 = markerOverlayModelFor(scene2, previous: model1);

      expect(identical(model2.points, model1.points), isFalse);
      expect(identical(model2.entries, model1.entries), isFalse);
      expect(model2.entries.map((e) => e.id), ['a']);
    });

    test('markers reordered rebuild points and entries fully', () {
      final scene1 = MapScene(markers: [_marker('a'), _marker('b')]);
      final model1 = markerOverlayModelFor(scene1);
      final scene2 = MapScene(markers: [_marker('b'), _marker('a')]);

      final model2 = markerOverlayModelFor(scene2, previous: model1);

      expect(identical(model2.points, model1.points), isFalse);
      expect(identical(model2.entries, model1.entries), isFalse);
      expect(model2.entries.map((e) => e.id), ['b', 'a']);
    });

    test(
      'an offscreen-only flip reuses points and entries -- the model is not '
      'built from SceneMarker.offscreen',
      () {
        final scene1 = MapScene(
          markers: [_marker('a', offscreen: false)],
        );
        final model1 = markerOverlayModelFor(scene1);
        final scene2 = MapScene(
          markers: [_marker('a', offscreen: true)],
        );

        final model2 = markerOverlayModelFor(scene2, previous: model1);

        expect(identical(model2.points, model1.points), isTrue);
        expect(identical(model2.entries, model1.entries), isTrue);
      },
    );
  });
}
