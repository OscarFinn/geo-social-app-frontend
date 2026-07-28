import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'ui/marker/cluster_preview_image.dart';
import 'ui/marker/marker_style.dart';
import 'ui/marker/text_card_image.dart';
import './cluster_snippets_provider.dart';
import './cluster_thumbnail_provider.dart';
import './preview_selection_provider.dart';

/// One slot's composed bitmap plus which seed it was composed for — the
/// provenance `mapSceneProvider` checks before attaching a slot's pooled
/// image name to a cluster, so a reassigned slot's stale bitmap never
/// renders on its new seed's cell while the replacement composes.
typedef SlotImage = ({String seedId, Uint8List bytes});

/// One slot's composed-bitmap inputs — value-equal, so an unchanged tuple
/// across a rebuild skips recomposition. Holds exactly what the composition
/// reads: an input the bitmap does not depend on would bust the cache and buy
/// a byte-identical recompose. [imageBytes] compares by reference (as
/// `Uint8List` has no value `==`), which matches [ClusterThumbnailNotifier]'s
/// stable-reference additive cache: the same key's bytes are always the same
/// object once fetched.
///
/// [snippet] is the discriminant between the two composition paths: non-null
/// means a resolved text card ([composeTextCardImage]), leaving [variant]/
/// [imageBytes] unused; null means a photo card ([composeClusterPreviewImage]),
/// which always sets [variant].
typedef _SlotInputs = ({
  String seedId,
  ClusterPreviewVariant? variant,
  Uint8List? imageBytes,
  String? snippet,
});

/// Composes the preview bitmap for every slot [previewSelectionProvider]
/// currently occupies — photo and resolved text-only seeds alike — from
/// [clusterSnippetsProvider] (post metadata: fetched image keys, body text)
/// and [clusterThumbnailProvider] (photo bytes). A slot recomposes only when
/// its inputs actually changed since the last time this ran — tracked per
/// slot index, not per seed, since a slot's identity is a pooled `addImage`
/// name a departed seed's successor reuses.
///
/// A text-only seed composes only once its post has resolved — the broken,
/// ellipsised body ([MarkerStyle.breakBody]'s output) baked into the frame
/// by [composeTextCardImage]. A still-loading text-only seed never composes at
/// all: it holds its slot number ([previewSelectionProvider] allocates one
/// regardless) but registers no bitmap, so it renders the shared static
/// loading skeleton frame (`kMarkerFrameTextSkeletonImage`) rather than a
/// per-slot composed one.
///
/// A camera/album seed renders [ClusterPreviewVariant.loading] at
/// [photoSize] until its image bytes arrive, then swaps to
/// [ClusterPreviewVariant.photo].
class ClusterPreviewImagesNotifier extends Notifier<Map<int, SlotImage>> {
  ClusterPreviewImagesNotifier({this.style = kMarkerStyle, double? bitmapScale})
    : _bitmapScaleOverride = bitmapScale;

  final MarkerStyle style;

  /// Pins the composition pixel scale; null resolves to the device pixel
  /// ratio at compose time (see [composeClusterPreviewImage]'s `scale` for
  /// why bitmaps are composed at device rather than logical resolution).
  final double? _bitmapScaleOverride;

  double get _bitmapScale =>
      _bitmapScaleOverride ??
      ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ??
      1.0;

  final Map<int, _SlotInputs> _lastInputs = {};
  final Map<int, Future<void>> _pending = {};
  Map<int, SlotImage> _images = const {};

  @override
  Map<int, SlotImage> build() {
    final selection = ref.watch(previewSelectionProvider);
    final posts = ref.watch(clusterSnippetsProvider).value ?? const {};
    final thumbnails = ref.watch(clusterThumbnailProvider);

    for (final cluster in selection.selected) {
      final seedId = cluster.seed.id;
      final slot = selection.slots[seedId];
      if (slot == null) continue;

      final _SlotInputs inputs;
      if (cluster.seed.postType == PostType.textOnly) {
        final post = posts[seedId];
        // Still loading: no bitmap to compose, no slot to occupy — the
        // shared skeleton frame renders in its place.
        if (post == null) continue;
        inputs = (
          seedId: seedId,
          variant: null,
          imageBytes: null,
          snippet: style.breakBody(post.body),
        );
      } else {
        final post = posts[seedId];
        final ClusterPreviewVariant variant;
        Uint8List? imageBytes;
        if (post == null) {
          variant = ClusterPreviewVariant.loading;
        } else {
          final bytes = post.image != null ? thumbnails[post.image!.key] : null;
          if (bytes != null) {
            variant = ClusterPreviewVariant.photo;
            imageBytes = bytes;
          } else {
            variant = ClusterPreviewVariant.loading;
          }
        }
        inputs = (
          seedId: seedId,
          variant: variant,
          imageBytes: imageBytes,
          snippet: null,
        );
      }

      if (_lastInputs[slot] == inputs) continue;
      _lastInputs[slot] = inputs;
      _pending[slot] = _compose(slot, inputs);
    }
    return _images;
  }

  Future<void> _compose(int slot, _SlotInputs inputs) async {
    if (settleProfiler.enabled) settleProfiler.recordCompositionStarted();
    final stopwatch = settleProfiler.enabled ? (Stopwatch()..start()) : null;
    try {
      final snippet = inputs.snippet;
      final bytes = snippet != null
          ? await composeTextCardImage(
              snippet: snippet,
              style: style,
              scale: _bitmapScale,
            )
          : await composeClusterPreviewImage(
              variant: inputs.variant!,
              size: style.photoSize,
              scale: _bitmapScale,
              imageBytes: inputs.imageBytes,
            );
      if (stopwatch != null) {
        settleProfiler.recordComposition(stopwatch.elapsedMicroseconds / 1000);
      }
      if (!ref.mounted) return;
      // A rebuild may have reassigned the slot while this composed; a
      // superseded result must never land, whichever future finishes first.
      if (_lastInputs[slot] != inputs) return;
      _images = {..._images, slot: (seedId: inputs.seedId, bytes: bytes)};
      state = _images;
    } catch (_) {
      // Leaves the slot's prior bitmap (or none) in place rather than
      // crashing on a decode failure from corrupt fetched bytes.
    } finally {
      _pending.remove(slot);
    }
  }

  /// Awaits every composition in flight at the moment of the call — the
  /// escape hatch tests use to settle fire-and-forget compositions before
  /// asserting on [state].
  Future<void> whenIdle() => Future.wait(_pending.values.toList());
}

final clusterPreviewImagesProvider =
    NotifierProvider<ClusterPreviewImagesNotifier, Map<int, SlotImage>>(
      ClusterPreviewImagesNotifier.new,
      name: 'clusterPreviewImages',
    );
