import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';

void main() {
  group('PhotoMarker', () {
    test('equal when slot matches', () {
      expect(const PhotoMarker(3), const PhotoMarker(3));
    });

    test('unequal on a different slot', () {
      expect(const PhotoMarker(3), isNot(const PhotoMarker(4)));
    });

    test('equal hashCodes for equal instances', () {
      expect(const PhotoMarker(3).hashCode, const PhotoMarker(3).hashCode);
    });
  });

  group('TextMarker', () {
    test('equal when snippet matches', () {
      expect(const TextMarker('hello'), const TextMarker('hello'));
    });

    test('equal while both loading (null snippet)', () {
      expect(const TextMarker(null), const TextMarker(null));
    });

    test('unequal on a different snippet', () {
      expect(const TextMarker('hello'), isNot(const TextMarker('world')));
    });

    test('loading is not equal to resolved', () {
      expect(const TextMarker(null), isNot(const TextMarker('hello')));
    });

    test('equal hashCodes for equal instances', () {
      expect(
        const TextMarker('hello').hashCode,
        const TextMarker('hello').hashCode,
      );
    });
  });

  group('MarkerForm', () {
    test('a PhotoMarker is never equal to a TextMarker', () {
      expect(const PhotoMarker(0), isNot(const TextMarker(null)));
    });
  });

  group('SceneMarker', () {
    SceneMarker marker({
      String id = 'a',
      double centroidLat = 51.5,
      double centroidLng = -0.1,
      double seedLat = 51.5,
      double seedLng = -0.1,
      MarkerForm form = const PhotoMarker(0),
      bool offscreen = false,
    }) => SceneMarker(
      id: id,
      centroidLat: centroidLat,
      centroidLng: centroidLng,
      seedLat: seedLat,
      seedLng: seedLng,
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

    test('unequal on a different seedLat', () {
      expect(marker(), isNot(marker(seedLat: 52.0)));
    });

    test('unequal on a different seedLng', () {
      expect(marker(), isNot(marker(seedLng: 0.0)));
    });

    test('unequal on a different form', () {
      expect(
        marker(form: const PhotoMarker(0)),
        isNot(marker(form: const PhotoMarker(1))),
      );
    });

    test('unequal on a different form kind, same-shaped payload', () {
      expect(
        marker(form: const PhotoMarker(0)),
        isNot(marker(form: const TextMarker(null))),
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
