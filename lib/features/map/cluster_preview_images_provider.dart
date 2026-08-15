import 'dart:collection';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'ui/marker/cluster_preview_image.dart';
import 'ui/marker/marker_style.dart';
import 'ui/marker/text_card_image.dart';
import './cluster_snippets_provider.dart';
import './cluster_thumbnail_provider.dart';
import './map_fetch_provider.dart';
import './preview_selection_provider.dart';

/// Ceiling on retained bitmaps — a backstop, not a retention policy. What
/// actually bounds the cache is the point set: an entry lives until its post
/// leaves it, which in any real disc keeps the total in the low hundreds at
/// worst. This exists so a pathologically dense one cannot grow the map
/// without limit, and is set far enough above the selection budget that it
/// should never fire. If it starts firing, the answer is a policy that scores
/// entries on likelihood of return, not a larger number.
const int kPreviewImageCacheCap = 256;

/// One post's composed-bitmap inputs — value-equal, so an unchanged tuple
/// across a rebuild skips recomposition. Holds exactly what the composition
/// reads: an input the bitmap does not depend on would bust the cache and buy
/// a byte-identical recompose. [imageBytes] compares by reference (as
/// `Uint8List` has no value `==`), which matches [ClusterThumbnailNotifier]'s
/// stable-reference additive cache: the same key's bytes are always the same
/// object once fetched.
///
/// [body] is the discriminant between the two composition paths: non-null
/// means a resolved text card ([composeTextCardImage]), leaving [variant]/
/// [imageBytes] unused; null means a photo card ([composeClusterPreviewImage]),
/// which always sets [variant]. Carries the raw post body, not the broken
/// form the composer actually renders — breaking is a pure function of body
/// and style, so raw-body equality decides recomposition exactly as
/// broken-text equality would, without paying for the break on every build.
typedef _CompositionInputs = ({
  ClusterPreviewVariant? variant,
  Uint8List? imageBytes,
  String? body,
});

/// Composes the preview bitmap for every post [previewSelectionProvider]
/// currently selects — photo and resolved text-only seeds alike — from
/// [clusterSnippetsProvider] (post metadata: fetched image keys, body text)
/// and [clusterThumbnailProvider] (photo bytes), keyed by post id. A post
/// recomposes only when its inputs actually changed since the last time this
/// ran.
///
/// Bitmaps outlive selection. Composing is the expensive part — canvas
/// paint, source thumbnail decode — while holding the finished image is
/// cheap, so a post that drops out of selection and later leads a cluster
/// again finds its bitmap still here. Two things bound that: an entry goes
/// when its post leaves the point set, and [maxEntries] backstops the rest.
///
/// A text-only seed composes only once its post has resolved — the broken,
/// ellipsised body ([MarkerStyle.breakBody]'s output) baked into the frame
/// by [composeTextCardImage]. A still-loading text-only seed never composes at
/// all: with no bytes to find, its card renders the loading skeleton instead.
///
/// A camera/album seed renders [ClusterPreviewVariant.loading] at
/// [photoSize] until its image bytes arrive, then swaps to
/// [ClusterPreviewVariant.photo].
///
/// Publishes at most once per frame. A finished composition merges into the
/// held map immediately, but that alone doesn't notify; the first pending
/// completion schedules a flush that publishes once, at the start of the
/// next frame, and later completions ride the same flush. A settle with
/// dozens of bitmaps landing costs one rebuild cascade (scene → derived
/// models → marker widgets) instead of one per bitmap — the cascade is what
/// was expensive, not the bitmap. No latency cost: a bitmap finishing
/// mid-frame was already painted on the following frame under the old
/// per-completion publish, and still is under the flush.
class ClusterPreviewImagesNotifier extends Notifier<Map<String, ui.Image>> {
  ClusterPreviewImagesNotifier({
    this.style = kMarkerStyle,
    double? bitmapScale,
    this.maxEntries = kPreviewImageCacheCap,
  }) : _bitmapScaleOverride = bitmapScale;

  final MarkerStyle style;

  /// See [kPreviewImageCacheCap] — constructor-settable so a test can pin a
  /// small value rather than composing hundreds of bitmaps to reach the real
  /// one.
  final int maxEntries;

  /// Pins the composition pixel scale; null resolves to the device pixel
  /// ratio at compose time (see [composeClusterPreviewImage]'s `scale` for
  /// why bitmaps are composed at device rather than logical resolution).
  final double? _bitmapScaleOverride;

  double get _bitmapScale =>
      _bitmapScaleOverride ??
      ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ??
      1.0;

  /// Retained posts' composition inputs in recency order: a `LinkedHashMap`
  /// iterates by insertion, and every use removes then reinserts its entry,
  /// so `keys.first` is always the least-recently-used one [_evictOverflow]
  /// drops — no separate recency list to maintain.
  final LinkedHashMap<String, _CompositionInputs> _lastInputs = LinkedHashMap();

  final Map<String, Future<void>> _pending = {};
  Map<String, ui.Image> _images = const {};

  /// Guards against scheduling more than one flush callback per frame —
  /// completions after the first merge silently and ride the pending one.
  bool _flushScheduled = false;

  /// The point set the retained entries were composed against, compared by
  /// identity exactly as the clustering pass compares its own — a
  /// same-content resend is not a new generation and must not cost the cache
  /// anything.
  NearPointColumns? _lastNear;

  @override
  Map<String, ui.Image> build() {
    final selection = ref.watch(previewSelectionProvider);
    final posts = ref.watch(clusterSnippetsProvider).value ?? const {};
    final thumbnails = ref.watch(clusterThumbnailProvider);
    final near = ref.watch(mapDataProvider.select((s) => s.near));

    if (!identical(near, _lastNear)) {
      _lastNear = near;
      final present = near.ids.toSet();
      _forget(_lastInputs.keys.where((id) => !present.contains(id)).toSet());
    }

    for (final cluster in selection) {
      final id = cluster.seed.id;

      final _CompositionInputs inputs;
      if (cluster.seed.postType == PostType.textOnly) {
        final post = posts[id];
        // Still loading: no bitmap to compose, and no bytes to find is
        // exactly what makes the card render its skeleton.
        if (post == null) continue;
        inputs = (variant: null, imageBytes: null, body: post.body);
      } else {
        final post = posts[id];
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
        inputs = (variant: variant, imageBytes: imageBytes, body: null);
      }

      final previous = _lastInputs.remove(id);
      // Reinserted whether or not anything changed: being selected is the
      // use that refreshes recency.
      _lastInputs[id] = inputs;
      if (previous == inputs) continue;
      _pending[id] = _compose(id, inputs);
    }

    _evictOverflow();
    return _images;
  }

  Future<void> _compose(String id, _CompositionInputs inputs) async {
    if (settleProfiler.enabled) settleProfiler.recordCompositionStarted();
    final stopwatch = settleProfiler.enabled ? (Stopwatch()..start()) : null;
    try {
      final body = inputs.body;
      final image = body != null
          ? await composeTextCardImage(
              snippet: style.breakBody(body),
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
      // The post's inputs may have changed (or the post left the point set
      // entirely) while this composed; a superseded result must never land,
      // whichever future finishes first.
      if (_lastInputs[id] != inputs) return;
      _images = {..._images, id: image};
      _scheduleFlush();
    } catch (_) {
      // Leaves the post's prior bitmap (or none) in place rather than
      // crashing on a decode failure from corrupt fetched bytes.
    } finally {
      _pending.remove(id);
    }
  }

  /// Publishes [_images] once, at the start of the next frame, coalescing
  /// however many completions land before then. `scheduleFrame()` covers the
  /// case a frame wasn't otherwise coming — the map sitting idle mid-settle.
  void _scheduleFlush() {
    if (_flushScheduled) return;
    _flushScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _flushScheduled = false;
      // The provider may have been disposed between scheduling and this
      // frame (e.g. navigating away mid-settle).
      if (!ref.mounted) return;
      state = _images;
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Drops [ids] from the input cache and the composed bitmaps together — the
  /// two are only ever correct in lockstep. Images left behind are
  /// unreachable; inputs left behind would match on the post's return and
  /// skip the very recomposition that refills it.
  void _forget(Set<String> ids) {
    if (ids.isEmpty) return;
    _lastInputs.removeWhere((id, _) => ids.contains(id));
    _images = {
      for (final entry in _images.entries)
        if (!ids.contains(entry.key)) entry.key: entry.value,
    };
  }

  void _evictOverflow() {
    while (_lastInputs.length > maxEntries) {
      _forget({_lastInputs.keys.first});
    }
  }

  /// Awaits every composition in flight at the moment of the call, then
  /// publishes — the escape hatch tests use to settle fire-and-forget
  /// compositions and read [state] without pumping a frame for the deferred
  /// flush. Any flush still scheduled after this fires later regardless; it
  /// republishes the same [_images] object, which is a no-op.
  Future<void> whenIdle() async {
    await Future.wait(_pending.values.toList());
    state = _images;
  }
}

final clusterPreviewImagesProvider =
    NotifierProvider<ClusterPreviewImagesNotifier, Map<String, ui.Image>>(
      ClusterPreviewImagesNotifier.new,
      name: 'clusterPreviewImages',
    );
