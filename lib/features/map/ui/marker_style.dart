/// Every value governing how a cluster marker looks, in one place.
///
/// These used to sit in five files, several of them load-bearing against each
/// other: text broken at one font size and rendered at another moves every
/// wrap point, and skeleton bars that don't start where real text starts make
/// the marker jump when its post resolves. That agreement was held by doc
/// comments asking callers to keep values in sync, which is a promise rather
/// than a mechanism.
///
/// Here the dependent values are **getters, not fields** — [textMaxWidthEms],
/// [textOffsetEms] and [skeletonBarLeftPx] cannot be set independently of what
/// they derive from, so retuning the look is one file and the cross-file
/// agreement holds structurally.
///
/// Deliberately excluded: `kSdfEdgeByte` (`rounded_rect_sdf.dart`) is
/// MapLibre's shader threshold rather than a tunable, and the preview budget
/// and stickiness margin govern on-screen density, which is behaviour rather
/// than appearance.
library;

import 'dart:ui' as ui;

import 'package:geo_social/core/utils/text_layout_utils.dart';

/// The shipped look. Every consumer takes a [MarkerStyle] defaulting to this,
/// so a test can pin the values its assertion depends on rather than
/// inheriting whatever the design currently is.
const kMarkerStyle = MarkerStyle();

/// [color] as the `#RRGGBB` string a style layer property takes. Alpha is
/// dropped: the spec carries opacity in its own properties, not in the colour.
String markerColorHex(ui.Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

class MarkerStyle {
  const MarkerStyle({
    this.photoSize = const ui.Size(80, 80),
    this.textSize = const ui.Size(176, 56),
    this.cornerRadiusPx = 8.0,
    this.frameColor = const ui.Color(0xFFFFFFFF),
    this.textInsetPx = 16.0,
    this.textFontSizePx = 12.0,
    this.textLineHeightMultiple = 1.2,
    this.textMaxLines = 2,
    this.textWidthMarginFraction = kDefaultMarkerTextWidthMarginFraction,
    this.textColor = const ui.Color(0xFF111111),
    this.skeletonGradientTopColor = const ui.Color(0xFFE6E6E6),
    this.skeletonGradientBottomColor = const ui.Color(0xFFCCCCCC),
    this.skeletonBarColor = const ui.Color(0xFFCCCCCC),
    this.skeletonAvatarColor = const ui.Color(0xFFB8B8B8),
    this.skeletonAvatarDiameterPx = 28.0,
    this.skeletonAvatarInsetPx = 4.0,
    this.skeletonBarPaddingPx = 8.0,
    this.skeletonBarHeightPx = 8.0,
    this.skeletonBarGapPx = 6.0,
    this.skeletonBarWidthFractions = const [1.0, 0.6],
    this.cardFloatPx = 64.0,
    this.connectorStrokeWidthPx = 3.0,
    this.connectorCornerRadiusPx = 6.0,
    this.connectorColor = const ui.Color(0xFFFFFFFF),
    this.connectorAlignmentEpsilonPx = 2.0,
    this.connectorRunBucketPx = 8.0,
    this.connectorMaxRunPx = 320.0,
  });

  // ── Frames ───────────────────────────────────────────────────────────────

  /// Photo-form frame size in logical px — square, per the design brief.
  final ui.Size photoSize;

  /// Text-form frame size in logical px. Height holds exactly
  /// [textMaxLines] full lines plus [skeletonBarPaddingPx] top and bottom, so
  /// the cutoff never lands mid-line.
  final ui.Size textSize;

  final double cornerRadiusPx;

  /// Fill of the resolved frames. The SDF frames carry no colour of their own
  /// and take this through `icon-color`; the text skeleton paints it directly.
  final ui.Color frameColor;

  // ── Text ─────────────────────────────────────────────────────────────────

  /// Distance from the frame's left edge to where body text starts. The
  /// skeleton's bars derive from it ([skeletonBarLeftPx]) so the two can't
  /// drift.
  final double textInsetPx;

  final double textFontSizePx;
  final double textLineHeightMultiple;
  final int textMaxLines;

  /// Slack [breakBody] wraps against, absorbing the difference between the
  /// font `TextPainter` measures and the one the map style renders. Shrinks
  /// once both name the same typeface.
  final double textWidthMarginFraction;

  final ui.Color textColor;

  // ── Skeletons ────────────────────────────────────────────────────────────

  final ui.Color skeletonGradientTopColor;
  final ui.Color skeletonGradientBottomColor;
  final ui.Color skeletonBarColor;
  final ui.Color skeletonAvatarColor;
  final double skeletonAvatarDiameterPx;
  final double skeletonAvatarInsetPx;
  final double skeletonBarPaddingPx;
  final double skeletonBarHeightPx;
  final double skeletonBarGapPx;

  /// Width of each stacked bar as a fraction of the space available to it,
  /// one entry per line — a shorter final bar reads as a ragged last line
  /// rather than a block of solid colour.
  final List<double> skeletonBarWidthFractions;

  // ── Connector ────────────────────────────────────────────────────────────

  /// How far above its ground point a card floats, in screen pixels. Applied
  /// as `icon-offset` rather than by padding the frame image, and folded into
  /// [textOffsetEms] so the text rides with its frame instead of drifting
  /// when either is retuned.
  final double cardFloatPx;

  final double connectorStrokeWidthPx;

  /// Radius of the connector's turns, independent of its stroke width.
  final double connectorCornerRadiusPx;

  final ui.Color connectorColor;

  /// Below this horizontal separation the connector's two endpoints count as
  /// vertically stacked and the step is dropped, rather than drawn as a
  /// barely-visible near-vertical slant.
  final double connectorAlignmentEpsilonPx;

  /// Length granularity of the shared strip library. Runs round up to a
  /// multiple of this, so a bounded set of images covers every connector
  /// instead of one bitmap per marker per settle.
  final double connectorRunBucketPx;

  /// Longest run the library covers. Anything past it has no strip to draw
  /// with, so it wants setting from the real worst case on device.
  final double connectorMaxRunPx;

  // ── Derived ──────────────────────────────────────────────────────────────

  /// `text-max-width`, which the style spec takes in ems of `text-size`
  /// rather than in pixels.
  double get textMaxWidthEms => textSize.width / textFontSizePx;

  /// `text-offset`, also in ems. The x component measures from the frame's
  /// centre out to [textInsetPx], since `text-anchor: left` still centres the
  /// block horizontally; the y component lifts the text half the frame's
  /// height, since `icon-anchor: bottom` puts the origin at the frame's foot.
  ui.Offset get textOffsetEms => ui.Offset(
    (-textSize.width / 2 + textInsetPx) / textFontSizePx,
    -(textSize.height / 2 + cardFloatPx) / textFontSizePx,
  );

  /// Left inset of the skeleton's placeholder bars. Deliberately not its own
  /// field: bars that don't begin where real text begins make the marker jump
  /// the moment its post resolves.
  double get skeletonBarLeftPx => textInsetPx;

  /// [body] broken and ellipsised to exactly what the text-marker layer's
  /// `textField` should render.
  ///
  /// The one place the five values governing line breaking are read together,
  /// so a caller cannot break at one font size while the layer renders at
  /// another.
  String breakBody(String body) => breakMarkerText(
    body: body,
    width: textSize.width,
    fontSize: textFontSizePx,
    lineHeightMultiple: textLineHeightMultiple,
    maxLines: textMaxLines,
    widthMarginFraction: textWidthMarginFraction,
  );
}
