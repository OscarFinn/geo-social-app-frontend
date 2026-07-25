import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/utils/text_layout_utils.dart';

const _ellipsis = '…';

/// Mirrors [breakMarkerText]'s own measurement so tests can size fixtures
/// against the real (test-font) metrics instead of guessing pixel widths
/// that only hold for one production typeface.
double _measure(String text, {String? fontFamily, double fontSize = 14}) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(fontFamily: fontFamily, fontSize: fontSize),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  return painter.width;
}

void main() {
  group('empty and whitespace input', () {
    test('empty string returns empty string', () {
      expect(
        breakMarkerText(
          body: '',
          width: 200,
          fontSize: 14,
          lineHeightMultiple: 1.2,
          maxLines: 3,
        ),
        '',
      );
    });

    test('whitespace-only input returns empty string', () {
      expect(
        breakMarkerText(
          body: '   \n\t  ',
          width: 200,
          fontSize: 14,
          lineHeightMultiple: 1.2,
          maxLines: 3,
        ),
        '',
      );
    });
  });

  group('text that already fits', () {
    test('short body on a generous width is returned unchanged', () {
      const body = 'hello world';
      final result = breakMarkerText(
        body: body,
        width: 100000,
        fontSize: 14,
        lineHeightMultiple: 1.2,
        maxLines: 3,
      );

      expect(result, body);
      expect(result.contains(_ellipsis), isFalse);
    });

    test('fits on fewer lines than the maximum', () {
      // Sized off two words' own measured width so the wrap point holds
      // under any font, not just one typeface's metrics.
      final wordWidth = _measure('wordword');
      final body = List.generate(6, (i) => 'wordword$i').join(' ');
      final result = breakMarkerText(
        body: body,
        width: wordWidth * 3,
        fontSize: 14,
        lineHeightMultiple: 1.2,
        maxLines: 10,
      );

      final lines = result.split('\n');
      expect(lines.length, lessThan(10));
      expect(result.contains(_ellipsis), isFalse);
      expect(result.replaceAll('\n', ' '), body);
    });
  });

  group('line budget', () {
    test('never exceeds maxLines regardless of content length', () {
      final body = List.generate(200, (i) => 'word$i').join(' ');
      for (final maxLines in [1, 2, 5]) {
        final result = breakMarkerText(
          body: body,
          width: 150,
          fontSize: 14,
          lineHeightMultiple: 1.2,
          maxLines: maxLines,
        );
        expect(result.split('\n').length, lessThanOrEqualTo(maxLines));
      }
    });
  });

  group('truncation', () {
    test('appends the ellipsis only when content had to be dropped', () {
      final body = List.generate(200, (i) => 'word$i').join(' ');
      final result = breakMarkerText(
        body: body,
        width: 150,
        fontSize: 14,
        lineHeightMultiple: 1.2,
        maxLines: 1,
      );

      expect(result.endsWith(_ellipsis), isTrue);
      // Only the truncated (last) line carries the ellipsis.
      final lines = result.split('\n');
      for (final line in lines.sublist(0, lines.length - 1)) {
        expect(line.contains(_ellipsis), isFalse);
      }
    });

    test('the ellipsis-bearing line fits the measured effective width', () {
      const fontSize = 14.0;
      const marginFraction = 0.9;
      final wordWidth = _measure('repeatedword');
      final body = List.generate(40, (_) => 'repeatedword').join(' ');
      final width = wordWidth * 3;

      final result = breakMarkerText(
        body: body,
        width: width,
        fontSize: fontSize,
        lineHeightMultiple: 1.2,
        maxLines: 1,
        widthMarginFraction: marginFraction,
      );

      expect(result.endsWith(_ellipsis), isTrue);
      final measuredWidth = _measure(result, fontSize: fontSize);
      expect(measuredWidth, lessThanOrEqualTo(width * marginFraction + 0.5));
    });

    test(
      'degenerate width still terminates and yields at least the ellipsis',
      () {
        final result = breakMarkerText(
          body: 'a b c d e f g',
          width: 0.001,
          fontSize: 14,
          lineHeightMultiple: 1.2,
          maxLines: 1,
        );

        expect(result, isNotEmpty);
        expect(result.endsWith(_ellipsis), isTrue);
      },
    );
  });

  group('single word longer than available width', () {
    test('the only word in the body is kept whole and unchanged', () {
      // Nothing follows it, so there is nothing to truncate — the
      // word-boundary rule means it is never split mid-word here.
      const body = 'supercalifragilisticexpialidocious';
      final result = breakMarkerText(
        body: body,
        width: 10,
        fontSize: 14,
        lineHeightMultiple: 1.2,
        maxLines: 1,
      );

      expect(result, body);
    });

    test(
      'an overlong first word followed by more content is truncated to fit',
      () {
        // Sized so the effective width comfortably fits the ellipsis plus a
        // couple of characters (so truncation can converge on something
        // that fits, rather than bottoming out at the bare ellipsis) while
        // staying far narrower than the 35-character first word (so
        // truncation is still forced) — both true under any font.
        const marginFraction = 0.9;
        final floor = _measure('${_ellipsis}ab');
        final width = (floor * 2) / marginFraction;

        final result = breakMarkerText(
          body: 'supercalifragilisticexpialidocious shortword',
          width: width,
          fontSize: 14,
          lineHeightMultiple: 1.2,
          maxLines: 1,
          widthMarginFraction: marginFraction,
        );

        expect(result.endsWith(_ellipsis), isTrue);
        final measuredWidth = _measure(result, fontSize: 14);
        expect(measuredWidth, lessThanOrEqualTo(width * marginFraction + 0.5));
      },
    );
  });

  group('width margin', () {
    test(
      'a tighter margin wraps to at least as many lines as a looser one',
      () {
        final wordWidth = _measure('wordword');
        final body = List.generate(8, (i) => 'wordword$i').join(' ');
        final width = wordWidth * 4;

        final loose = breakMarkerText(
          body: body,
          width: width,
          fontSize: 14,
          lineHeightMultiple: 1.2,
          maxLines: 10,
          widthMarginFraction: 1.0,
        );
        final tight = breakMarkerText(
          body: body,
          width: width,
          fontSize: 14,
          lineHeightMultiple: 1.2,
          maxLines: 10,
          widthMarginFraction: 0.5,
        );

        expect(
          tight.split('\n').length,
          greaterThanOrEqualTo(loose.split('\n').length),
        );
      },
    );
  });

  group('font family', () {
    test('accepts an explicit font family without throwing', () {
      expect(
        () => breakMarkerText(
          body: 'hello world this is a marker body',
          width: 120,
          fontSize: 14,
          lineHeightMultiple: 1.2,
          maxLines: 2,
          fontFamily: 'Roboto',
        ),
        returnsNormally,
      );
    });
  });

  group('invalid input', () {
    test('maxLines must be positive', () {
      expect(
        () => breakMarkerText(
          body: 'hello',
          width: 100,
          fontSize: 14,
          lineHeightMultiple: 1.2,
          maxLines: 0,
        ),
        throwsA(isA<AssertionError>()),
      );
    });
  });
}
