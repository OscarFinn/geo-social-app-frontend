import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay_model.dart';

SceneMarker _marker(
  String id, {
  double seedLat = 0,
  double seedLng = 0,
  double centroidLat = 0,
  double centroidLng = 0,
}) => SceneMarker(
  id: id,
  centroidLat: centroidLat,
  centroidLng: centroidLng,
  seedLat: seedLat,
  seedLng: seedLng,
  form: const PhotoMarker(0),
);

void main() {
  group('markerOverlayModelFor', () {
    test('an empty scene builds an empty model', () {
      final model = markerOverlayModelFor(MapScene.empty);

      expect(model.points, isEmpty);
      expect(model.entries, isEmpty);
    });

    test('one marker becomes one lng/lat pair, seed coordinates only', () {
      final scene = MapScene(
        markers: [
          _marker('a', seedLat: 51.5, seedLng: -0.1, centroidLat: 9, centroidLng: 9),
        ],
      );

      final model = markerOverlayModelFor(scene);

      // Engine convention: flat lng, then lat -- centroid coordinates (9, 9)
      // must not leak into the seed-only points list.
      expect(model.points, equals([-0.1, 51.5]));
    });

    test('every marker in scene order gets its own point pair in that order', () {
      final scene = MapScene(
        markers: [
          _marker('a', seedLat: 1, seedLng: 2),
          _marker('b', seedLat: 3, seedLng: 4),
          _marker('c', seedLat: 5, seedLng: 6),
        ],
      );

      final model = markerOverlayModelFor(scene);

      expect(model.points, equals([2, 1, 4, 3, 6, 5]));
    });

    test('entries carry the seed id in scene order', () {
      final scene = MapScene(
        markers: [_marker('a'), _marker('b'), _marker('c')],
      );

      final model = markerOverlayModelFor(scene);

      expect(model.entries.map((e) => e.id), ['a', 'b', 'c']);
    });

    test(
      'each entry.seedIdx addresses that marker\'s own pair in points, by '
      'construction -- not just by coincidence of order',
      () {
        final scene = MapScene(
          markers: [
            _marker('a', seedLat: 10, seedLng: 20),
            _marker('b', seedLat: 30, seedLng: 40),
          ],
        );

        final model = markerOverlayModelFor(scene);

        for (final entry in model.entries) {
          final want = scene.markers.firstWhere((m) => m.id == entry.id);
          final lngIdx = entry.seedIdx * 2;
          final latIdx = lngIdx + 1;
          expect(model.points[lngIdx], want.seedLng);
          expect(model.points[latIdx], want.seedLat);
        }
      },
    );

    test('seedIdx values are 0, 1, 2, ... in scene order', () {
      final scene = MapScene(
        markers: [_marker('a'), _marker('b'), _marker('c')],
      );

      final model = markerOverlayModelFor(scene);

      expect(model.entries.map((e) => e.seedIdx), [0, 1, 2]);
    });
  });
}
