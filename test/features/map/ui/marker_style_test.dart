import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/utils/text_layout_utils.dart';
import 'package:geo_social/features/map/ui/marker/marker_style.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Nothing here uses kMarkerStyle: a default-valued style would pin these
  // assertions to whatever the shipped look happens to be, and retuning it
  // would break tests that are about the relationships, not the values.
  const style = MarkerStyle(
    textSize: ui.Size(200, 60),
    textInsetPx: 20,
    textFontSizePx: 10,
    textLineHeightMultiple: 1.5,
    textMaxLines: 3,
    cardFloatPx: 40,
  );

  group('layer geometry', () {
    test('text wrap width is the frame width expressed in ems', () {
      expect(style.textMaxWidthEms, 20.0);
    });

    test('horizontal text offset places the inset edge from frame centre', () {
      // text-anchor left measures from the frame's centre, so the offset is
      // the distance from centre out to the inset edge.
      expect(style.textOffsetEms.dx, (-200 / 2 + 20) / 10);
    });

    test('vertical text offset lifts the block from the bottom anchor', () {
      // icon-anchor is bottom, so the text comes up half the frame to sit
      // centred within it. The card's float is deliberately absent: an offset
      // is applied before the perspective and gets distorted under pitch, so
      // the float is a screen-space translate on both the icon and the text
      // instead, and the two ride together without either being stretched.
      expect(style.textOffsetEms.dy, -(60 / 2) / 10);
    });

    test('the text offset is independent of the card float', () {
      const higher = MarkerStyle(
        textSize: ui.Size(200, 60),
        textFontSizePx: 10,
        cardFloatPx: 90,
      );
      expect(higher.textOffsetEms.dy, style.textOffsetEms.dy);
    });
  });

  group('skeleton alignment', () {
    test('placeholder bars start exactly where real text starts', () {
      // Not merely equal today — derived, so the two cannot be retuned apart
      // and make the marker jump when its post resolves.
      expect(style.skeletonBarLeftPx, style.textInsetPx);
    });

    test('bar left tracks a changed text inset', () {
      const wider = MarkerStyle(textInsetPx: 32);
      expect(wider.skeletonBarLeftPx, 32);
    });
  });

  group('breakBody', () {
    test('breaks at the style\'s own measurements', () {
      const body =
          'the quick brown fox jumps over the lazy dog and keeps '
          'running well past the end of the frame';

      expect(
        style.breakBody(body),
        breakMarkerText(
          body: body,
          width: style.textSize.width,
          fontSize: style.textFontSizePx,
          lineHeightMultiple: style.textLineHeightMultiple,
          maxLines: style.textMaxLines,
          widthMarginFraction: style.textWidthMarginFraction,
        ),
      );
    });

    test('honours the line budget', () {
      const body =
          'one two three four five six seven eight nine ten eleven '
          'twelve thirteen fourteen fifteen sixteen seventeen eighteen';
      expect(style.breakBody(body).split('\n').length, lessThanOrEqualTo(3));
    });

    test('a narrower frame breaks sooner', () {
      const body = 'alpha bravo charlie delta echo foxtrot golf hotel';
      const narrow = MarkerStyle(
        textSize: ui.Size(80, 60),
        textFontSizePx: 10,
        textMaxLines: 3,
      );
      expect(
        narrow.breakBody(body).split('\n').first.length,
        lessThan(style.breakBody(body).split('\n').first.length),
      );
    });

    test('empty body gives an empty string, not a stray ellipsis', () {
      expect(style.breakBody('   '), '');
    });
  });
}
