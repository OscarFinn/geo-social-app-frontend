import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/ui/marker/marker_style.dart';
import 'package:geo_social/features/map/ui/marker/text_card_image.dart';

// Pinned rather than kMarkerStyle's defaults, per the project's own rule:
// a tunable retune must not break a test built against explicit values.
const _style = MarkerStyle(
  textSize: ui.Size(200, 80),
  cornerRadiusPx: 8,
  frameColor: ui.Color(0xFFFFFFFF),
  textInsetPx: 16,
  textFontSizePx: 14,
  textLineHeightMultiple: 1.2,
  textColor: ui.Color(0xFF111111),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('dimensions', () {
    for (final scale in [1.0, 1.5]) {
      test('decodes at exactly textSize * $scale', () async {
        final bytes = await composeTextCardImage(
          snippet: 'hello',
          style: _style,
          scale: scale,
        );
        final image = await _decodePng(bytes);
        expect(image.width, (_style.textSize.width * scale).ceil());
        expect(image.height, (_style.textSize.height * scale).ceil());
      });
    }

    test(
      'unaffected by how many lines the already-broken snippet carries',
      () async {
        final oneLine = await _decodePng(
          await composeTextCardImage(snippet: 'hello', style: _style),
        );
        final threeLines = await _decodePng(
          await composeTextCardImage(
            snippet: 'hello\nworld\nagain',
            style: _style,
          ),
        );
        expect(threeLines.width, oneLine.width);
        expect(threeLines.height, oneLine.height);
      },
    );
  });

  test('same inputs give identical bytes', () async {
    final a = await composeTextCardImage(snippet: 'hello world', style: _style);
    final b = await composeTextCardImage(snippet: 'hello world', style: _style);
    expect(a, equals(b));
  });

  test(
    'the frame is filled with frameColor away from where the text sits',
    () async {
      final bytes = await composeTextCardImage(snippet: 'hi', style: _style);
      final image = await _decodePng(bytes);
      final raw = await _rawRgba(image);

      // A single short line is vertically centred and nowhere near the top
      // or bottom edge, so both are bare frame fill.
      final top = _pixelAt(raw, image.width, image.width ~/ 2, 2);
      final bottom = _pixelAt(
        raw,
        image.width,
        image.width ~/ 2,
        image.height - 2,
      );

      expect(top, [..._rgb(_style.frameColor), 255]);
      expect(bottom, [..._rgb(_style.frameColor), 255]);
    },
  );

  test(
    'the literal corner sits outside the rounded shape (transparent)',
    () async {
      final bytes = await composeTextCardImage(snippet: 'hi', style: _style);
      final image = await _decodePng(bytes);
      final raw = await _rawRgba(image);
      expect(_pixelAt(raw, image.width, 0, 0)[3], lessThan(10));
    },
  );

  test(
    'the body text actually paints ink somewhere in its expected band',
    () async {
      final bytes = await composeTextCardImage(
        snippet: 'hello world',
        style: _style,
      );
      final image = await _decodePng(bytes);
      final raw = await _rawRgba(image);

      // The text is vertically centred and starts textInsetPx from the left —
      // scan a generous box around that rather than pin one glyph pixel, since
      // exact glyph coverage depends on the test font.
      var sawInk = false;
      for (
        var y = (_style.textSize.height / 2 - _style.textFontSizePx).round();
        y <= (_style.textSize.height / 2 + _style.textFontSizePx).round();
        y++
      ) {
        for (
          var x = _style.textInsetPx.round();
          x < (_style.textInsetPx + 80).round();
          x++
        ) {
          if (_pixelAt(raw, image.width, x, y) !=
              [..._rgb(_style.frameColor), 255]) {
            sawInk = true;
            break;
          }
        }
        if (sawInk) break;
      }
      expect(
        sawInk,
        isTrue,
        reason:
            'expected at least one non-frame-colour pixel where the body renders',
      );
    },
  );
}

Future<ui.Image> _decodePng(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

Future<ByteData> _rawRgba(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return data!;
}

List<int> _pixelAt(ByteData raw, int width, int x, int y) {
  final offset = (y * width + x) * 4;
  return [
    raw.getUint8(offset),
    raw.getUint8(offset + 1),
    raw.getUint8(offset + 2),
    raw.getUint8(offset + 3),
  ];
}

List<int> _rgb(ui.Color color) => [
  (color.r * 255.0).round(),
  (color.g * 255.0).round(),
  (color.b * 255.0).round(),
];
