/// Card content for one marker, switched on its [MarkerForm] -- the parity
/// first cut: a composed bitmap for a resolved form, a flat skeleton for a
/// post still resolving. Positioning is the [Flow] delegate's job
/// (`marker_overlay.dart`); this widget only ever renders at its own natural
/// size.
library;

import 'dart:typed_data' show Uint8List;

import 'package:flutter/widgets.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart';

import '../marker/marker_style.dart';

/// Renders [id]'s composed bitmap from [previewImages], laid out per [form].
/// A [PhotoMarker] and a resolved [TextMarker] both read their bitmap the
/// same way -- both are composed upstream into an already-framed PNG, so
/// neither needs its own layout logic here.
///
/// The two forms differ in what shows before content. A photo's very first
/// bytes are already a composed skeleton frame, so a photo card with no bytes
/// yet renders nothing and every later change is a provider swap on a live
/// image (gapless). A text card is the one path that starts on a widget-drawn
/// skeleton, so that skeleton must stay visible through BOTH pre-content
/// windows -- bytes not yet in [previewImages], and the frames the landed
/// bitmap's codec needs to decode -- or the card visibly blanks between
/// skeleton and content. Hence the text path passes the skeleton as
/// [_MarkerCardBitmap.underlay] rather than switching widgets on resolve.
class MarkerCard extends StatelessWidget {
  const MarkerCard({
    super.key,
    required this.id,
    required this.form,
    required this.previewImages,
  }) : _retainedBytes = null,
       _isRetained = false;

  /// A leaving/retained card: paints exactly [bytes] — captured the instant
  /// this marker left the overlay's model — instead of resolving against a
  /// live [previewImages] map, which is free to drop this post's bytes as
  /// soon as it is no longer in the model.
  const MarkerCard.retained({
    super.key,
    required this.id,
    required this.form,
    Uint8List? bytes,
  }) : previewImages = const {},
       _retainedBytes = bytes,
       _isRetained = true;

  /// Seed post id — the key this card's own bytes are held under.
  final String id;

  final MarkerForm form;
  final Map<String, Uint8List> previewImages;
  final Uint8List? _retainedBytes;
  final bool _isRetained;

  @override
  Widget build(BuildContext context) {
    final bytes = _isRetained ? _retainedBytes : previewImages[id];
    return switch (form) {
      PhotoMarker() => _MarkerCardBitmap(bytes: bytes),
      TextMarker() => _MarkerCardBitmap(
        bytes: bytes,
        underlay: const _MarkerCardSkeleton(),
      ),
    };
  }
}

/// Paints [bytes] at its authored logical size, or nothing while they
/// haven't landed yet.
///
/// [MemoryImage.scale] is the standard Flutter reverse of the same math the
/// card composers apply going in (`text_card_image.dart`,
/// `cluster_preview_image.dart`): compose at [scale] physical pixels per
/// logical pixel, then let the display side divide back out by the same
/// factor, so the card lands at its logical size regardless of the
/// composing/display device's ratio. Reading the ratio here rather than
/// baking in a card-family size keeps this correct for any composer this
/// grows to cover.
class _MarkerCardBitmap extends StatelessWidget {
  const _MarkerCardBitmap({required this.bytes, this.underlay});

  final Uint8List? bytes;

  /// Painted beneath the image (and alone while [bytes] is null), so the
  /// card always shows it until real content covers it -- including the
  /// frames a just-landed bitmap's codec needs, when the image itself paints
  /// nothing. An always-painted underlay has no swap to mistime, unlike a
  /// frameBuilder/gapless handoff. Null -- no pre-content stand-in: absence
  /// renders nothing.
  final Widget? underlay;

  @override
  Widget build(BuildContext context) {
    final bytes = this.bytes;
    final underlay = this.underlay;
    if (bytes == null) return underlay ?? const SizedBox.shrink();
    final image = Image.memory(
      bytes,
      scale: MediaQuery.devicePixelRatioOf(context),
      gaplessPlayback: true,
    );
    if (underlay == null) return image;
    return Stack(children: [underlay, image]);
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
