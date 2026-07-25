import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/ui/connector_elbow.dart';
import 'package:geo_social/features/map/ui/marker_style.dart';

void main() {
  const style = MarkerStyle(
    connectorStrokeWidthPx: 4,
    connectorCornerRadiusPx: 10,
    connectorAlignmentEpsilonPx: 2,
  );

  group('image names', () {
    test('runs name their bucket, so equal-length runs share an image', () {
      expect(connectorRunImageName(48), 'connector-run-48');
      expect(connectorRunImageName(48), connectorRunImageName(48));
    });

    test('the corner is a single shared name at every orientation', () {
      expect(kConnectorCornerImage, 'connector-corner');
    });
  });

  group('the registerable set', () {
    test('is one corner plus a strip per bucket up to the longest run', () {
      final names = connectorImageNames(maxRunPx: 40, bucketPx: 8);
      expect(names, contains(kConnectorCornerImage));
      expect(names.where((n) => n.startsWith('connector-run-')), [
        'connector-run-8',
        'connector-run-16',
        'connector-run-24',
        'connector-run-32',
        'connector-run-40',
      ]);
    });

    test('stays small enough to register once rather than per settle', () {
      // The whole point of decomposing: a bounded shared library instead of
      // a bitmap per marker per camera settle.
      expect(connectorImageNames(maxRunPx: 400, bucketPx: 8), hasLength(51));
    });

    test('the composed set registers exactly the names features ask for', () {
      // A strip registered under a name nothing references draws nothing,
      // and does it silently.
      TestWidgetsFlutterBinding.ensureInitialized();
      return expectLater(
        composeConnectorImageSet(
          maxRunPx: 40,
          bucketPx: 8,
          style: style,
        ).then((set) => set.map((i) => i.name).toList()),
        completion(connectorImageNames(maxRunPx: 40, bucketPx: 8)),
      );
    });
  });

  group('features', () {
    final features = connectorFeatures(
      seedId: 'seed-1',
      seedLat: 51.5,
      seedLng: -0.12,
      groundScreen: (sx: 100, sy: 400),
      cardScreen: (sx: 160, sy: 280),
      sortKey: 400,
      style: style,
      bucketPx: 8,
    );

    test('one feature per drawn piece', () {
      expect(features, hasLength(5));
    });

    test('every piece is anchored at the seed, differing only by offset', () {
      for (final f in features) {
        expect(f['geometry']['coordinates'], [-0.12, 51.5]);
      }
      final offsets = {
        for (final f in features) f['properties']['iconOffset'].toString(),
      };
      expect(offsets, hasLength(greaterThan(1)));
    });

    test('every piece carries the marker\'s sort key, so they draw as one', () {
      for (final f in features) {
        expect(f['properties']['sortKey'], 400);
      }
    });

    test('every piece carries the seed id, so culling groups them', () {
      // Sort key orders; it cannot identify, since two markers at the same
      // screen depth would share one.
      for (final f in features) {
        expect(f['properties']['seedId'], 'seed-1');
      }
    });

    test('runs reference a bucketed strip and corners the shared image', () {
      final images = [for (final f in features) f['properties']['iconImage']];
      expect(images.where((i) => i == kConnectorCornerImage), hasLength(2));
      expect(
        images.where((i) => (i as String).startsWith('connector-run-')),
        hasLength(3),
      );
    });

    test('the horizontal run is the strip turned a quarter turn', () {
      final rotations = [
        for (final f in features)
          if ((f['properties']['iconImage'] as String).startsWith(
            'connector-run-',
          ))
            f['properties']['iconRotate'],
      ];
      expect(rotations.where((r) => r == 90), hasLength(1));
      expect(rotations.where((r) => r == 0), hasLength(2));
    });

    test('a vertical connector emits a single piece', () {
      final straight = connectorFeatures(
        seedId: 'seed-1',
        seedLat: 51.5,
        seedLng: -0.12,
        groundScreen: (sx: 100, sy: 400),
        cardScreen: (sx: 101, sy: 280),
        sortKey: 400,
        style: style,
        bucketPx: 8,
      );
      expect(straight, hasLength(1));
    });

    test('zero-length runs are dropped rather than registered empty', () {
      // Endpoints closer than the corner radius leave nothing to draw
      // between the turns.
      final tight = connectorFeatures(
        seedId: 'seed-1',
        seedLat: 51.5,
        seedLng: -0.12,
        groundScreen: (sx: 100, sy: 400),
        cardScreen: (sx: 118, sy: 384),
        sortKey: 400,
        style: style,
        bucketPx: 8,
      );
      for (final f in tight) {
        final image = f['properties']['iconImage'] as String;
        expect(image, isNot('connector-run-0'));
      }
    });
  });
}
