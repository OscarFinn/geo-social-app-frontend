import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'ui/cluster_preview_image.dart';
import './cluster_snippets_provider.dart';
import './cluster_thumbnail_provider.dart';
import './preview_selection_provider.dart';

/// Default photo-form frame size in logical px — a square, per the design
/// brief. Tunable.
const ui.Size kDefaultPhotoPreviewSize = ui.Size(80, 80);

/// One slot's composed bitmap plus which seed it was composed for — the
/// provenance `mapSceneProvider` checks before attaching a slot's pooled
/// image name to a cluster, so a reassigned slot's stale bitmap never
/// renders on its new seed's cell while the replacement composes.
typedef SlotImage = ({String seedId, Uint8List bytes});

/// Default text-form frame size in logical px — wider than tall, per the
/// design brief. Height is sized to the composer's defaults for exactly two
/// full lines (top padding + 2 × fontSize × lineHeight) plus bottom
/// clearance for the avatar's spill, so the cutoff never lands mid-line and
/// the avatar never sits over text. Tunable, but keep it derived from those
/// values.
const ui.Size kDefaultTextPreviewSize = ui.Size(176, 56);

/// One slot's composed-bitmap inputs — value-equal, so an unchanged tuple
/// across a rebuild skips recomposition. [imageBytes]/[avatarBytes] compare
/// by reference (as `Uint8List` has no value `==`), which matches
/// [ClusterThumbnailNotifier]'s stable-reference additive cache: the same
/// key's bytes are always the same object once fetched.
typedef _SlotInputs = (
  String seedId,
  ClusterPreviewVariant variant,
  Uint8List? imageBytes,
  Uint8List? avatarBytes,
  String? textSnippet,
  ui.Size size,
);

/// Composes the preview bitmap for every slot [previewSelectionProvider]
/// currently occupies, from [clusterSnippetsProvider] (post metadata —
/// which form, and the body text a text-form preview shows) and
/// [clusterThumbnailProvider] (fetched image/avatar bytes). A slot recomposes
/// only when its inputs actually changed since the last time this ran —
/// tracked per slot index, not per seed, since a slot's identity is a pooled
/// `addImage` name a departed seed's successor reuses.
///
/// A camera/album seed renders [ClusterPreviewVariant.loading] at
/// [photoSize] until its image bytes arrive, then swaps to
/// [ClusterPreviewVariant.photo]; a text-only seed renders
/// [ClusterPreviewVariant.text] at [textSize] as soon as its post is known
/// (no fetch needed — the body is already in hand), falling back to
/// [ClusterPreviewVariant.loading] at that same size only for the brief gap
/// before [clusterSnippetsProvider] resolves it. The full post body is
/// passed through untruncated — [composeClusterPreviewImage]'s own
/// line-based ellipsis clips it to what actually fits the frame.
class ClusterPreviewImagesNotifier extends Notifier<Map<int, SlotImage>> {
  ClusterPreviewImagesNotifier({
    this.photoSize = kDefaultPhotoPreviewSize,
    this.textSize = kDefaultTextPreviewSize,
    double? bitmapScale,
  }) : _bitmapScaleOverride = bitmapScale;

  final ui.Size photoSize;
  final ui.Size textSize;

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

      final post = posts[seedId];
      final isTextForm = cluster.seed.postType == PostType.textOnly;
      final size = isTextForm ? textSize : photoSize;

      final ClusterPreviewVariant variant;
      Uint8List? imageBytes;
      Uint8List? avatarBytes;
      String? textSnippet;
      if (post == null) {
        variant = ClusterPreviewVariant.loading;
      } else {
        avatarBytes = post.avatar != null ? thumbnails[post.avatar!.key] : null;
        if (isTextForm) {
          variant = ClusterPreviewVariant.text;
          textSnippet = post.body;
        } else {
          final bytes = post.image != null ? thumbnails[post.image!.key] : null;
          if (bytes != null) {
            variant = ClusterPreviewVariant.photo;
            imageBytes = bytes;
          } else {
            variant = ClusterPreviewVariant.loading;
          }
        }
      }

      final inputs = (seedId, variant, imageBytes, avatarBytes, textSnippet, size);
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
      final bytes = await composeClusterPreviewImage(
        variant: inputs.$2,
        size: inputs.$6,
        scale: _bitmapScale,
        imageBytes: inputs.$3,
        avatarBytes: inputs.$4,
        textSnippet: inputs.$5,
      );
      if (stopwatch != null) {
        settleProfiler.recordComposition(stopwatch.elapsedMicroseconds / 1000);
      }
      if (!ref.mounted) return;
      // A rebuild may have reassigned the slot while this composed; a
      // superseded result must never land, whichever future finishes first.
      if (_lastInputs[slot] != inputs) return;
      _images = {..._images, slot: (seedId: inputs.$1, bytes: bytes)};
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
