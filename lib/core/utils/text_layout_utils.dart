import 'package:flutter/painting.dart';

/// Default [breakMarkerText] `widthMarginFraction`.
///
/// The measurement style ([TextPainter] with no `fontFamily`) and the
/// eventual render font (a MapLibre style's own default) are metrically
/// close but not identical, so a line measured as exactly fitting can render
/// slightly wider and spill past a fixed-height frame. Wrapping against a
/// fraction of the true width absorbs that gap; shrink it once both sides
/// name the same font. Tunable.
const double kDefaultMarkerTextWidthMarginFraction = 0.9;

const String _ellipsis = '…';

/// Breaks [body] into the exact `\n`-joined string a MapLibre symbol layer's
/// `textField` should render.
///
/// MapLibre wraps at `text-max-width` and draws every line it produces —
/// there is no line cap and no ellipsis anywhere in its property set — so a
/// fixed-size marker frame can only hold text that was already broken and
/// clipped before being handed to the layer. Width is measured with
/// [TextPainter] against `[width] * [widthMarginFraction]` rather than
/// guessed from character counts, since a proportional font makes counts
/// meaningless. Text wraps at word boundaries up to [maxLines] lines; if
/// [body] doesn't fit, the last line is truncated and an ellipsis appended,
/// walking the break back — word by word, then character by character —
/// until the ellipsis-bearing line fits too.
///
/// [fontFamily] and [widthMarginFraction] must describe whatever the symbol
/// layer actually renders with: a `null` family measures Flutter's own
/// fallback font, not the map style's, which is what the margin exists to
/// absorb until a typeface is pinned on both sides.
///
/// Whitespace — including any newlines already in [body] — is collapsed
/// before rewrapping. This function owns line breaking end to end, so a
/// break the caller typed is not preserved over one placed at the real
/// measured width.
String breakMarkerText({
  required String body,
  required double width,
  required double fontSize,
  required double lineHeightMultiple,
  required int maxLines,
  String? fontFamily,
  double widthMarginFraction = kDefaultMarkerTextWidthMarginFraction,
}) {
  assert(maxLines > 0, 'maxLines must be at least 1');

  final trimmed = body.trim();
  if (trimmed.isEmpty) return '';

  final style = TextStyle(
    fontFamily: fontFamily,
    fontSize: fontSize,
    height: lineHeightMultiple,
  );
  double measure(String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    return painter.width;
  }

  final effectiveWidth = width * widthMarginFraction;
  final words = trimmed.split(RegExp(r'\s+'));
  final lines = <String>[];
  var index = 0;
  while (index < words.length && lines.length < maxLines) {
    var line = words[index];
    var consumed = 1;
    while (index + consumed < words.length) {
      final candidate = '$line ${words[index + consumed]}';
      if (measure(candidate) > effectiveWidth) break;
      line = candidate;
      consumed++;
    }
    lines.add(line);
    index += consumed;
  }

  if (index < words.length) {
    lines[lines.length - 1] = _truncateWithEllipsis(
      lines.last,
      effectiveWidth,
      measure,
    );
  }

  return lines.join('\n');
}

/// Shortens [line] — first by dropping trailing words, then trailing
/// characters once a single word remains — until `line` plus the ellipsis
/// measures within [effectiveWidth] per [measure]. Bottoms out at the bare
/// ellipsis if even that doesn't fit, rather than looping forever.
String _truncateWithEllipsis(
  String line,
  double effectiveWidth,
  double Function(String) measure,
) {
  var candidate = line;
  while (candidate.isNotEmpty &&
      measure('$candidate$_ellipsis') > effectiveWidth) {
    final lastSpace = candidate.lastIndexOf(' ');
    candidate = lastSpace == -1
        ? candidate.substring(0, candidate.length - 1)
        : candidate.substring(0, lastSpace);
  }
  return candidate.isEmpty ? _ellipsis : '$candidate$_ellipsis';
}
