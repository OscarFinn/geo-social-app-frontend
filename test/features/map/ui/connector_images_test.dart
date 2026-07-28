import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/ui/marker/connector_elbow.dart';
import 'package:geo_social/features/map/ui/marker/marker_style.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const style = MarkerStyle(
    connectorStrokeWidthPx: 4,
    connectorCornerRadiusPx: 10,
    connectorColor: ui.Color(0xFFFF0000),
  );

  group('composeConnectorRunImage', () {
    test('is a strip one stroke wide and the run long', () async {
      final image = await _decodePng(
        await composeConnectorRunImage(lengthPx: 60, style: style),
      );
      expect(image.width, 4);
      expect(image.height, 60);
    });

    test('scale multiplies pixel dimensions only', () async {
      final image = await _decodePng(
        await composeConnectorRunImage(lengthPx: 60, style: style, scale: 2),
      );
      expect(image.width, 8);
      expect(image.height, 120);
    });

    test('is solid the whole way down, so joins never show a seam', () async {
      final image = await _decodePng(
        await composeConnectorRunImage(lengthPx: 60, style: style),
      );
      final raw = await _rawRgba(image);
      for (final y in [0, 30, 59]) {
        expect(
          _pixelAt(raw, image.width, image.width ~/ 2, y),
          [255, 0, 0, 255],
          reason: 'row $y should carry the connector colour',
        );
      }
    });

    test(
      'a zero-length run composes to nothing rather than throwing',
      () async {
        final bytes = await composeConnectorRunImage(lengthPx: 0, style: style);
        expect(bytes, isNotEmpty);
      },
    );

    test('same inputs give identical bytes', () async {
      final a = await composeConnectorRunImage(lengthPx: 60, style: style);
      final b = await composeConnectorRunImage(lengthPx: 60, style: style);
      expect(a, equals(b));
    });
  });

  group('composeConnectorCornerImage', () {
    test('is square, sized to the radius plus the stroke', () async {
      final image = await _decodePng(
        await composeConnectorCornerImage(radiusPx: 10, style: style),
      );
      expect(image.width, 24);
      expect(image.height, image.width);
    });

    test(
      'the turn vertex is the image centre, so rotation is about it',
      () async {
        // Rotating the square about its centre maps the arc onto the other
        // three turn orientations exactly; that only holds if the vertex the
        // arc turns around is the centre.
        final image = await _decodePng(
          await composeConnectorCornerImage(radiusPx: 10, style: style),
        );
        final raw = await _rawRgba(image);
        final centre = image.width ~/ 2;

        // The base turn arrives from below the vertex and leaves to the right,
        // so its two tangent points are a radius below and a radius right of
        // the centre, and the arc joins them through the down-right quadrant.
        // Probed a pixel inside each end: the tangent point itself is where
        // the stroke stops, so the pixel starting there is already past it.
        expect(
          _pixelAt(raw, image.width, centre, centre + 9)[3],
          greaterThan(200),
        );
        expect(
          _pixelAt(raw, image.width, centre + 9, centre)[3],
          greaterThan(200),
        );
        // Midway round the turn, at 45° — well clear of either boundary.
        final mid = (10 - 10 / math.sqrt2).round();
        expect(
          _pixelAt(raw, image.width, centre + mid, centre + mid)[3],
          greaterThan(200),
        );
        // The vertex itself is inside the turn, so nothing is drawn there.
        expect(_pixelAt(raw, image.width, centre, centre)[3], lessThan(40));
      },
    );

    test('the three unused quadrants are empty', () async {
      final image = await _decodePng(
        await composeConnectorCornerImage(radiusPx: 10, style: style),
      );
      final raw = await _rawRgba(image);
      final centre = image.width ~/ 2;
      for (final probe in [
        (centre - 8, centre - 8),
        (centre + 8, centre - 8),
        (centre - 8, centre + 8),
      ]) {
        expect(
          _pixelAt(raw, image.width, probe.$1, probe.$2)[3],
          lessThan(40),
          reason: 'quadrant at ${probe.$1},${probe.$2} should be empty',
        );
      }
    });
  });
}

Future<ui.Image> _decodePng(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

Future<Uint8List> _rawRgba(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return data!.buffer.asUint8List();
}

List<int> _pixelAt(Uint8List raw, int width, int x, int y) {
  final offset = (y * width + x) * 4;
  return raw.sublist(offset, offset + 4);
}
