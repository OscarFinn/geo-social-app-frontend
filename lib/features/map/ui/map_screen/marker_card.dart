/// Card content for one marker, switched on its [MarkerForm] -- the parity
/// first cut: a composed bitmap for a resolved form, a flat skeleton for a
/// post still resolving. Positioning is the [Flow] delegate's job
/// (`marker_overlay.dart`); this widget only ever renders at its own natural
/// size.
library;

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart';

import '../marker/marker_style.dart';

/// Renders [id]'s composed bitmap from [previewImages], laid out per [form].
/// A [PhotoMarker] and a [TextMarker] both read their bitmap the same
/// way -- both are composed upstream into an already-framed [ui.Image], so
/// neither needs its own layout logic here.
///
/// The two forms differ in what shows before content. A photo's very first
/// image is already a composed skeleton frame, so a photo card with no image
/// yet renders nothing and every later change is a provider swap on a live
/// image. A text card is the one path that starts on a widget-drawn
/// skeleton, so that skeleton must stay visible until an image lands in
/// [previewImages] -- [RawImage] paints synchronously, with no codec decode
/// to stay covered through, so that is the only pre-content window left --
/// or the card visibly blanks between skeleton and content. Hence the text
/// path passes the skeleton as [_MarkerCardBitmap.underlay] rather than
/// switching widgets on resolve.
class MarkerCard extends StatelessWidget {
  const MarkerCard({
    super.key,
    required this.id,
    required this.form,
    required this.previewImages,
  }) : _retainedImage = null,
       _isRetained = false;

  /// A leaving/retained card: paints exactly [image] — captured the instant
  /// this marker left the overlay's model — instead of resolving against a
  /// live [previewImages] map, which is free to drop this post's image as
  /// soon as it is no longer in the model.
  const MarkerCard.retained({
    super.key,
    required this.id,
    required this.form,
    ui.Image? image,
  }) : previewImages = const {},
       _retainedImage = image,
       _isRetained = true;

  /// Seed post id — the key this card's own image is held under.
  final String id;

  final MarkerForm form;
  final Map<String, ui.Image> previewImages;
  final ui.Image? _retainedImage;
  final bool _isRetained;

  @override
  Widget build(BuildContext context) {
    final image = _isRetained ? _retainedImage : previewImages[id];
    return switch (form) {
      PhotoMarker() => _MarkerCardBitmap(image: image),
      TextMarker() => _MarkerCardBitmap(
        image: image,
        underlay: const _MarkerCardSkeleton(),
      ),
    };
  }
}

/// Paints [image] at its authored logical size, or nothing while it
/// hasn't landed yet.
///
/// [RawImage.scale] is the reverse of the same math the card composers apply
/// going in (`text_card_image.dart`, `cluster_preview_image.dart`): compose
/// at [scale] physical pixels per logical pixel, then let the display side
/// divide back out by the same factor, so the card lands at its logical size
/// regardless of the composing/display device's ratio. Reading the ratio
/// here rather than baking in a card-family size keeps this correct for any
/// composer this grows to cover.
class _MarkerCardBitmap extends StatelessWidget {
  const _MarkerCardBitmap({required this.image, this.underlay});

  final ui.Image? image;

  /// Painted beneath the image (and alone while [image] is null), so the
  /// card always shows it until real content covers it. [RawImage] paints
  /// synchronously the instant it has an image, so there is no decode
  /// window to stay covered through here -- only the window before [image]
  /// itself lands. Null -- no pre-content stand-in: absence renders nothing.
  final Widget? underlay;

  @override
  Widget build(BuildContext context) {
    final image = this.image;
    final underlay = this.underlay;
    if (image == null) return underlay ?? const SizedBox.shrink();
    final raw = RawImage(
      image: image,
      scale: MediaQuery.devicePixelRatioOf(context),
    );
    if (underlay == null) return raw;
    return Stack(children: [underlay, raw]);
  }
}

/// Loading-state stand-in for a [TextMarker] whose post hasn't resolved (or
/// whose bitmap hasn't landed) yet -- a flat panel at the text card's own
/// frame size, so the layout doesn't jump when the real bitmap arrives.
///
/// The composed skeleton bitmap (gradient, avatar circle, text bars) needs an
/// async raster pass with nothing synchronous to reuse per build, so this is
/// a plain box rather than that composition -- filled with the same palette
/// ([MarkerStyle]'s own skeleton tokens, not the unrelated map-layer one) so
/// retuning the loading look stays one place regardless of which route draws
/// it.
class _MarkerCardSkeleton extends StatelessWidget {
  const _MarkerCardSkeleton();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: kMarkerStyle.skeletonGradientTopColor,
      borderRadius: BorderRadius.circular(kMarkerStyle.cornerRadiusPx),
    ),
    child: SizedBox(
      width: kMarkerStyle.textSize.width,
      height: kMarkerStyle.textSize.height,
    ),
  );
}
