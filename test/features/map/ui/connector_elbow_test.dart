import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/utils/connector_elbow.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('computeConnectorElbowGeometry', () {
    test('steps at the midpoint of the vertical distance', () {
      final geometry = computeConnectorElbowGeometry(
        groundScreen: const ui.Offset(100, 300),
        cardScreen: const ui.Offset(140, 200),
        strokeWidthPx: 4.0,
      );

      expect(geometry.degenerate, isFalse);
      expect(geometry.vertices, [
        const ui.Offset(100, 300),
        const ui.Offset(100, 250),
        const ui.Offset(140, 250),
        const ui.Offset(140, 200),
      ]);
    });

    test('mirrors the step when the ground marker projects above the card', () {
      final geometry = computeConnectorElbowGeometry(
        groundScreen: const ui.Offset(100, 200),
        cardScreen: const ui.Offset(140, 300),
        strokeWidthPx: 4.0,
      );

      expect(geometry.degenerate, isFalse);
      expect(geometry.vertices, [
        const ui.Offset(100, 200),
        const ui.Offset(100, 250),
        const ui.Offset(140, 250),
        const ui.Offset(140, 300),
      ]);
    });

    test('degenerates to a plain vertical within the alignment epsilon', () {
      final geometry = computeConnectorElbowGeometry(
        groundScreen: const ui.Offset(100, 300),
        cardScreen: const ui.Offset(100.5, 200),
        strokeWidthPx: 4.0,
        alignmentEpsilonPx: 1.0,
      );

      expect(geometry.degenerate, isTrue);
      // Card's x snaps to the ground marker's own x, so the line is truly
      // vertical rather than a barely-visible slant.
      expect(geometry.vertices, [
        const ui.Offset(100, 300),
        const ui.Offset(100, 200),
      ]);
    });

    test('a separation just past the epsilon still steps', () {
      final geometry = computeConnectorElbowGeometry(
        groundScreen: const ui.Offset(100, 300),
        cardScreen: const ui.Offset(101.5, 200),
        strokeWidthPx: 4.0,
        alignmentEpsilonPx: 1.0,
      );

      expect(geometry.degenerate, isFalse);
      expect(geometry.vertices, hasLength(4));
    });

    test(
      'bounds and icon offset for a representative non-degenerate delta',
      () {
        final geometry = computeConnectorElbowGeometry(
          groundScreen: const ui.Offset(100, 300),
          cardScreen: const ui.Offset(140, 200),
          strokeWidthPx: 4.0,
        );

        expect(geometry.bounds, const ui.Rect.fromLTRB(98, 198, 142, 302));
        // Assumes icon-anchor: 'center'. The ground marker sits 2px right of
        // and 102px below the (stroke-inflated) top-left corner of a
        // 44x104 image, so pulling the image back by (20, -50) from its own
        // centre lands that point exactly on the projected feature position.
        expect(geometry.iconOffset, const ui.Offset(20, -50));
      },
    );

    test('bounds and icon offset for the degenerate case', () {
      final geometry = computeConnectorElbowGeometry(
        groundScreen: const ui.Offset(100, 300),
        cardScreen: const ui.Offset(100.5, 200),
        strokeWidthPx: 4.0,
        alignmentEpsilonPx: 1.0,
      );

      expect(geometry.bounds, const ui.Rect.fromLTRB(98, 198, 102, 302));
      expect(geometry.iconOffset, const ui.Offset(0, -50));
    });

    test('the mirrored case is the vertical mirror of the ordinary one', () {
      final ordinary = computeConnectorElbowGeometry(
        groundScreen: const ui.Offset(100, 300),
        cardScreen: const ui.Offset(140, 200),
        strokeWidthPx: 4.0,
      );
      final mirrored = computeConnectorElbowGeometry(
        groundScreen: const ui.Offset(100, 200),
        cardScreen: const ui.Offset(140, 300),
        strokeWidthPx: 4.0,
      );

      final ordinaryYs = ordinary.vertices.map((v) => v.dy).toList();
      final mirroredYs = mirrored.vertices.map((v) => v.dy).toList();
      expect(mirroredYs, ordinaryYs.reversed.toList());
    });
  });

  group('composeConnectorElbowImage', () {
    for (final scale in [1.0, 2.0]) {
      test('decodes at the geometry bounds size * $scale (stepped)', () async {
        const groundScreen = ui.Offset(100, 300);
        const cardScreen = ui.Offset(140, 200);
        const strokeWidthPx = 4.0;

        final geometry = computeConnectorElbowGeometry(
          groundScreen: groundScreen,
          cardScreen: cardScreen,
          strokeWidthPx: strokeWidthPx,
        );
        final bytes = await composeConnectorElbowImage(
          groundScreen: groundScreen,
          cardScreen: cardScreen,
          strokeWidthPx: strokeWidthPx,
          scale: scale,
        );
        final image = await _decodePng(bytes);

        expect(image.width, (geometry.bounds.width * scale).ceil());
        expect(image.height, (geometry.bounds.height * scale).ceil());
      });

      test(
        'decodes at the geometry bounds size * $scale (degenerate)',
        () async {
          const groundScreen = ui.Offset(100, 300);
          const cardScreen = ui.Offset(100.5, 200);
          const strokeWidthPx = 4.0;
          const alignmentEpsilonPx = 1.0;

          final geometry = computeConnectorElbowGeometry(
            groundScreen: groundScreen,
            cardScreen: cardScreen,
            strokeWidthPx: strokeWidthPx,
            alignmentEpsilonPx: alignmentEpsilonPx,
          );
          final bytes = await composeConnectorElbowImage(
            groundScreen: groundScreen,
            cardScreen: cardScreen,
            strokeWidthPx: strokeWidthPx,
            alignmentEpsilonPx: alignmentEpsilonPx,
            scale: scale,
          );
          final image = await _decodePng(bytes);

          expect(image.width, (geometry.bounds.width * scale).ceil());
          expect(image.height, (geometry.bounds.height * scale).ceil());
        },
      );
    }

    test('same inputs give identical bytes', () async {
      Future<Uint8List> compose() => composeConnectorElbowImage(
        groundScreen: const ui.Offset(100, 300),
        cardScreen: const ui.Offset(140, 200),
        strokeWidthPx: 4.0,
        cornerRadiusPx: 6.0,
      );

      final a = await compose();
      final b = await compose();
      expect(a, equals(b));
    });

    test('a corner radius larger than the step does not throw', () async {
      // The horizontal step here (2px) is far shorter than the requested
      // radius, which exercises the per-corner clamp rather than pushing
      // the rounding past the opposite corner.
      final bytes = await composeConnectorElbowImage(
        groundScreen: const ui.Offset(100, 300),
        cardScreen: const ui.Offset(102, 200),
        strokeWidthPx: 4.0,
        cornerRadiusPx: 40.0,
      );

      expect(bytes, isNotEmpty);
    });

    test(
      'endpoints sharing a y do not throw (zero-length adjacent segment)',
      () async {
        final bytes = await composeConnectorElbowImage(
          groundScreen: const ui.Offset(100, 250),
          cardScreen: const ui.Offset(140, 250),
          strokeWidthPx: 4.0,
        );

        expect(bytes, isNotEmpty);
      },
    );
  });
}

Future<ui.Image> _decodePng(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}
