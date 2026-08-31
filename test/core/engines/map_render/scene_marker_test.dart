import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';

void main() {
  group('PhotoMarker', () {
    test('any two are equal', () {
      expect(const PhotoMarker(), const PhotoMarker());
    });

    test('equal hashCodes for equal instances', () {
      expect(const PhotoMarker().hashCode, const PhotoMarker().hashCode);
    });
  });

  group('TextMarker', () {
    test('any two are equal', () {
      expect(const TextMarker(), const TextMarker());
    });

    test('equal hashCodes for equal instances', () {
      expect(const TextMarker().hashCode, const TextMarker().hashCode);
    });
  });

  group('MarkerForm', () {
    test('a PhotoMarker is never equal to a TextMarker', () {
      expect(const PhotoMarker(), isNot(const TextMarker()));
    });
  });

  group('SceneMarker', () {
    SceneMarker marker({
      String id = 'a',
      double centroidLat = 51.5,
      double centroidLng = -0.1,
      double leaderLat = 51.5,
      double leaderLng = -0.1,
      MarkerForm form = const PhotoMarker(),
      bool offscreen = false,
    }) => SceneMarker(
      id: id,
      postId: id,
      centroidLat: centroidLat,
      centroidLng: centroidLng,
      leaderLat: leaderLat,
      leaderLng: leaderLng,
      form: form,
      offscreen: offscreen,
    );

    test('equal when every field matches', () {
      expect(marker(), marker());
    });

    test('unequal on a different id', () {
      expect(marker(), isNot(marker(id: 'b')));
    });

    test('unequal on a different centroidLat', () {
      expect(marker(), isNot(marker(centroidLat: 52.0)));
    });

    test('unequal on a different centroidLng', () {
      expect(marker(), isNot(marker(centroidLng: 0.0)));
    });

    test('unequal on a different leaderLat', () {
      expect(marker(), isNot(marker(leaderLat: 52.0)));
    });

    test('unequal on a different leaderLng', () {
      expect(marker(), isNot(marker(leaderLng: 0.0)));
    });

    test('unequal on a different form kind', () {
      expect(
        marker(form: const PhotoMarker()),
        isNot(marker(form: const TextMarker())),
      );
    });

    test('unequal on a different offscreen flag', () {
      expect(marker(), isNot(marker(offscreen: true)));
    });

    test('equal hashCodes for equal markers', () {
      expect(marker().hashCode, marker().hashCode);
    });
  });
}
