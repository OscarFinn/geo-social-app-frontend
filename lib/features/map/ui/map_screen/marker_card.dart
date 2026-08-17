/// Card content for one marker, switched on its [MarkerForm]. A photo's
/// decoded pixels are the only raster asset; frame, border, body text and
/// skeleton are plain widget layout. Positioning is the [Flow] delegate's
/// job (`marker_overlay.dart`); this widget only ever renders at its own
/// frame size ([cardFrameSizeFor]).
library;

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart';

import 'marker_connector_path.dart' show cardFrameSizeFor;
import '../marker/marker_style.dart';

/// Renders [id]'s content from [photoImages]/[cardBodies], laid out per
/// [form] at exactly [cardFrameSizeFor]'s size -- the same dimensions
/// [drill_fit.dart] and the connector solver route against, so sizing can
/// never disagree between the two.
///
/// The two forms differ in what shows before content resolves: [_PhotoCard]
/// shows a flat gradient panel until [photoImages] holds a decoded bitmap,
/// and [_TextCard] shows grey line-bar placeholders until [cardBodies] holds
/// a body string.
class MarkerCard extends StatelessWidget {
  const MarkerCard({
    super.key,
    required this.id,
    required this.form,
    required this.photoImages,
    required this.cardBodies,
  }) : _retainedImage = null,
       _retainedBody = null,
       _isRetained = false;

  /// A leaving/retained card: paints exactly [image]/[body] — captured the
  /// instant this marker left the overlay's model — instead of resolving
  /// against a live map, which is free to drop this post's content as soon
  /// as it is no longer in the model.
  const MarkerCard.retained({
    super.key,
    required this.id,
    required this.form,
    ui.Image? image,
    String? body,
  }) : photoImages = const {},
       cardBodies = const {},
       _retainedImage = image,
       _retainedBody = body,
       _isRetained = true;

  /// Seed post id — the key this card's own content is held under.
  final String id;

  final MarkerForm form;
  final Map<String, ui.Image> photoImages;
  final Map<String, String> cardBodies;
  final ui.Image? _retainedImage;
  final String? _retainedBody;
  final bool _isRetained;

  @override
  Widget build(BuildContext context) {
    final size = cardFrameSizeFor(form);
    final content = switch (form) {
      PhotoMarker() => _PhotoCard(
        image: _isRetained ? _retainedImage : photoImages[id],
      ),
      TextMarker() => _TextCard(
        body: _isRetained ? _retainedBody : cardBodies[id],
      ),
    };
    return SizedBox(width: size.width, height: size.height, child: content);
  }
}

/// A photo card's frame: square corners, [MarkerStyle.photoFrameBorderWidthPx]
/// of solid [MarkerStyle.photoFrameBorderColor] border. Fills with [image]
/// cover-cropped to the frame, or [_PhotoSkeleton] while it hasn't landed
/// yet.
class _PhotoCard extends StatelessWidget {
  const _PhotoCard({required this.image});
  final ui.Image? image;

  @override
  Widget build(BuildContext context) {
    final style = kMarkerStyle;
    final image = this.image;
    return Container(
      clipBehavior: Clip.hardEdge,
      decoration: BoxDecoration(
        border: Border.all(
          color: style.photoFrameBorderColor,
          width: style.photoFrameBorderWidthPx,
        ),
      ),
      child: image == null
          ? const _PhotoSkeleton()
          : RawImage(image: image, fit: BoxFit.cover),
    );
  }
}

/// Loading-state stand-in for a [PhotoMarker] whose bytes haven't decoded
/// yet — a flat gradient panel at the card's own frame size, so the layout
/// never jumps when the real bitmap arrives.
class _PhotoSkeleton extends StatelessWidget {
  const _PhotoSkeleton();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          kMarkerStyle.skeletonGradientTopColor,
          kMarkerStyle.skeletonGradientBottomColor,
        ],
      ),
    ),
  );
}

/// A text card's frame: square corners plus a subtle border, so overlapping
/// cards read clearly against each other and against the map beneath.
/// [MarkerStyle.textGutterWidthPx] of empty space precedes the content —
/// reserved avatar real estate, taken out of the body's own available width
/// rather than the frame's.
class _TextCard extends StatelessWidget {
  const _TextCard({required this.body});
  final String? body;

  @override
  Widget build(BuildContext context) {
    final style = kMarkerStyle;
    final body = this.body;
    return Container(
      clipBehavior: Clip.hardEdge,
      decoration: BoxDecoration(
        color: style.frameColor,
        border: Border.all(
          color: style.textFrameBorderColor,
          width: style.textFrameBorderWidthPx,
        ),
      ),
      padding: EdgeInsets.only(
        left: style.textGutterWidthPx,
        right: style.textInsetPx,
      ),
      alignment: Alignment.centerLeft,
      child: body == null
          ? _TextSkeletonBars(style: style)
          : Text(
              body,
              maxLines: style.textMaxLines,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: style.textColor,
                fontSize: style.textFontSizePx,
                height: style.textLineHeightMultiple,
              ),
            ),
    );
  }
}

/// Grey line-bar placeholders standing in for [TextMarker]'s body until it
/// resolves — one bar per [MarkerStyle.skeletonBarWidthFractions] entry,
/// stacked inside the same frame padding the real body renders in, so
/// swapping to content never reflows the card.
class _TextSkeletonBars extends StatelessWidget {
  const _TextSkeletonBars({required this.style});
  final MarkerStyle style;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var i = 0; i < style.skeletonBarWidthFractions.length; i++) ...[
        if (i > 0) SizedBox(height: style.skeletonBarGapPx),
        FractionallySizedBox(
          widthFactor: style.skeletonBarWidthFractions[i],
          child: ColoredBox(
            color: style.skeletonBarColor,
            child: SizedBox(height: style.skeletonBarHeightPx),
          ),
        ),
      ],
    ],
  );
}
