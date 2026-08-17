/// Every value governing how a cluster marker looks, in one place. Dependent
/// values are **getters, not fields** — [textMaxWidthEms], [textOffsetEms]
/// and [skeletonBarLeftPx] cannot be set independently of what they derive
/// from, so retuning the look keeps their cross-value agreement structurally.
///
/// Deliberately excluded: `kSdfEdgeByte` (`rounded_rect_sdf.dart`) is
/// MapLibre's shader threshold rather than a tunable, and the preview budget
/// and stickiness margin govern on-screen density, which is behaviour rather
/// than appearance.
library;

import 'dart:ui' as ui;

import 'package:geo_social/core/engines/map_render/connector_geometry.dart';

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
    this.photoFrameBorderColor = const ui.Color(0xFFFFFFFF),
    this.photoFrameBorderWidthPx = 2.0,
    this.textInsetPx = 16.0,
    this.textFontSizePx = 12.0,
    this.textLineHeightMultiple = 1.2,
    this.textMaxLines = 2,
    this.textColor = const ui.Color(0xFF111111),
    this.textGutterWidthPx = 24.0,
    this.textFrameBorderColor = const ui.Color(0x33000000),
    this.textFrameBorderWidthPx = 1.0,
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
    this.cardFloatPx = 32.0,
    this.connectorStrokeWidthPx = 3.0,
    this.connectorCornerRadiusPx = 6.0,
    this.connectorTightCornerRadiusPx = 3.0,
    this.connectorColor = const ui.Color(0xFFFFFFFF),
    this.connectorAlignmentEpsilonPx = 2.0,
    this.connectorCornerClearancePx = 4.0,
    this.connectorMinRunPx = 4.0,
    this.connectorPointerWidthPx = 14.0,
    this.connectorPointerHeightPx = 10.0,
    this.connectorPointerProtrusionPx = 4.0,
    this.connectorRunBucketPx = 2.0,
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

  /// Photo frame's border. The widget border consumes its own width rather
  /// than adding to it, so this cannot grow the frame past [photoSize] —
  /// its outer edge always sits exactly on the frame's own bounds.
  final ui.Color photoFrameBorderColor;
  final double photoFrameBorderWidthPx;

  // ── Text ─────────────────────────────────────────────────────────────────

  /// Distance from the frame's left edge to where body text starts. The
  /// skeleton's bars derive from it ([skeletonBarLeftPx]) so the two can't
  /// drift. The card widget also reuses this as its content area's right-edge
  /// padding, on the far side of [textGutterWidthPx].
  final double textInsetPx;

  final double textFontSizePx;
  final double textLineHeightMultiple;
  final int textMaxLines;

  final ui.Color textColor;

  /// Empty space reserved at a text card's left edge before its content area
  /// -- avatar real estate, nothing drawn there yet. Comes out of the body
  /// text's own available width; the frame's outer size is unaffected.
  final double textGutterWidthPx;

  /// Text frame's outline. Subtle by design -- its only job is keeping
  /// overlapping cards, and a card against the map beneath it, readable.
  final ui.Color textFrameBorderColor;
  final double textFrameBorderWidthPx;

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

  /// Fallback turn radius for the near field, where the legs are too short to
  /// carry [connectorCornerRadiusPx]. Squaring the turn off instead would read
  /// as inconsistent against every other corner on screen, so the shape
  /// tightens rather than changing kind.
  final double connectorTightCornerRadiusPx;

  final ui.Color connectorColor;

  /// Below this separation across the attachment edge, the ground point counts
  /// as square on to it and the connector runs straight out, rather than being
  /// drawn as a barely-visible near-aligned turn.
  final double connectorAlignmentEpsilonPx;

  /// How far past the card's own corner radius an attachment must stay from a
  /// corner. Feeds [connectorCornerMarginPx].
  final double connectorCornerClearancePx;

  /// Shortest run, beyond what a turn's radius consumes, that still reads as a
  /// segment rather than a nub. Sets where the stepped shape gives way to a
  /// single turn.
  final double connectorMinRunPx;

  final double connectorPointerWidthPx;
  final double connectorPointerHeightPx;

  /// How far the pointer's tip stands off the card edge it marks.
  final double connectorPointerProtrusionPx;

  /// Length granularity of the shared strip library.
  ///
  /// A run's image is centred on the run, so the excess from rounding up spills
  /// half at each end — past the ground point at one and into the corner arc at
  /// the other. That makes this an accuracy budget rather than a memory dial:
  /// the visible error is half this value, so it stays small enough to be
  /// invisible and the library absorbs the cost.
  final double connectorRunBucketPx;

  /// Longest run the strip library covers. A run past it has no strip long
  /// enough and falls short, so it wants setting from the real worst case on
  /// device rather than guessed.
  final double connectorMaxRunPx;

  // ── Derived ──────────────────────────────────────────────────────────────

  /// The strip library's lengths, ascending. Runs round up onto an entry, so a
  /// bounded set of images covers every connector instead of one bitmap per
  /// marker per settle.
  ///
  /// Derived rather than listed, so the granularity and the bound are each set
  /// in one place and the images that have to satisfy them cannot disagree.
  List<double> get connectorRunBucketsPx => [
    for (
      var length = connectorRunBucketPx;
      length <= connectorMaxRunPx;
      length += connectorRunBucketPx
    )
      length,
  ];

  /// How far along an edge from either of its corners a connector may attach.
  /// Deliberately not its own field: the attachment exists to clear the card's
  /// rounded corner, so it has to move when [cornerRadiusPx] does.
  double get connectorCornerMarginPx =>
      cornerRadiusPx + connectorCornerClearancePx;

  /// The turn radii the corner image library carries, widest first — the order
  /// the shape ladder tries them in.
  List<double> get connectorCornerRadiiPx => [
    connectorCornerRadiusPx,
    connectorTightCornerRadiusPx,
  ];

  /// `text-max-width`, which the style spec takes in ems of `text-size`
  /// rather than in pixels.
  double get textMaxWidthEms => textSize.width / textFontSizePx;

  /// `text-offset`, also in ems. The x component measures from the frame's
  /// centre out to [textInsetPx], since `text-anchor: left` still centres the
  /// block horizontally; the y component lifts the text half the frame's
  /// height, since `icon-anchor: bottom` puts the origin at the frame's foot.
  ///
  /// [cardFloatPx] is deliberately not folded in here. An offset is applied
  /// ahead of the perspective divide, so under pitch it is stretched in
  /// proportion to its own length and the frame stops being the distance above
  /// its ground point that everything downstream assumes. The float is a
  /// screen-space translate on the icon and the text alike instead, which lands
  /// after projection and so cannot be distorted.
  ui.Offset get textOffsetEms => ui.Offset(
    (-textSize.width / 2 + textInsetPx) / textFontSizePx,
    -(textSize.height / 2) / textFontSizePx,
  );

  /// Left inset of the skeleton's placeholder bars. Deliberately not its own
  /// field: bars that don't begin where real text begins make the marker jump
  /// the moment its post resolves.
  double get skeletonBarLeftPx => textInsetPx;

  /// This style's connector-geometry tunables alone, resolved to the plain
  /// values `core/engines/map_render/connector_geometry.dart`'s engine-side
  /// solver takes — that file cannot import this one back (`core` must not
  /// depend on `features/map`), so the adaptation happens here instead.
  ConnectorGeometryStyle get connectorGeometryStyle => ConnectorGeometryStyle(
    cornerRadiusPx: cornerRadiusPx,
    connectorCornerClearancePx: connectorCornerClearancePx,
    connectorAlignmentEpsilonPx: connectorAlignmentEpsilonPx,
    connectorTightCornerRadiusPx: connectorTightCornerRadiusPx,
    connectorMinRunPx: connectorMinRunPx,
    connectorCornerRadiusPx: connectorCornerRadiusPx,
    connectorPointerProtrusionPx: connectorPointerProtrusionPx,
    connectorRunBucketsPx: connectorRunBucketsPx,
  );
}
