/// The drill/preview pipeline's three prefetch caches as one state object:
/// they form a strict producer chain (seed posts → thumbnail keys →
/// decoded bitmaps), so one notifier drives the stages directly.
///
/// The notifier resolves display posts via [resolveClusterDisplayPosts]
/// against its own `_snippets` field instead of watching
/// `clusterDisplayPostsProvider` — that provider reads this one, so the
/// watch would be a cycle Riverpod rejects. The standalone provider stays
/// for consumers that only need the resolved posts.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/core/observability/memory_probe_provider.dart';
import 'package:geo_social/core/observability/reload_probe.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
// seam: map→posts — paged posts and posts_api are posts vocabulary.
import '../posts/paged_posts_provider.dart';
import 'ui/marker/cluster_preview_image.dart';
import './cluster_snippets_provider.dart';
import './cluster_thumbnail_provider.dart';
import './drill_focal_provider.dart';
import './location_last_known_provider.dart';
import './map_fetch_provider.dart';
import './cluster_preview_selection_provider.dart';

/// Ceiling on retained bitmaps — a backstop, not a retention policy. See
/// [ClusterMediaCacheNotifier.composeImages].
const int kPreviewImageCacheCap = 256;

/// How long a failed thumbnail fetch blanks its key before the next
/// selection rebuild may re-attempt it. Tunable.
const Duration kDefaultThumbnailRetryAfter = Duration(seconds: 15);

/// [snippets] is the seed [Post] cache ([ClusterSnippetsApi]); [thumbnails]
/// is fetched photo/avatar bytes keyed by media key; [previewImages] is the
/// decoded bitmap for each photo-form display post, keyed by cluster seed
/// id. Each collection is additive and never evicted except
/// [previewImages], which drops with its post's point set and backstops at
/// [kPreviewImageCacheCap].
///
/// Equality compares each collection by reference, not content: the
/// notifier replaces a collection instance only when its content changed,
/// so a fresh wrapper built around unchanged collections must not read as
/// "changed" to Riverpod and double-publish.
class ClusterMediaCacheState {
  const ClusterMediaCacheState({
    required this.snippets,
    required this.thumbnails,
    required this.previewImages,
  });

  final Map<String, Post> snippets;
  final Map<String, Uint8List> thumbnails;
  final Map<String, ui.Image> previewImages;

  @override
  bool operator ==(Object other) =>
      other is ClusterMediaCacheState &&
      identical(snippets, other.snippets) &&
      identical(thumbnails, other.thumbnails) &&
      identical(previewImages, other.previewImages);

  @override
  int get hashCode => Object.hash(
    identityHashCode(snippets),
    identityHashCode(thumbnails),
    identityHashCode(previewImages),
  );
}

const int _kSnippetBatchSize = 50; // mirrors kPostsByIdsLimit

/// Drives the three prefetch stages; each stage keeps its own trigger and
/// eviction rules. Fetches are fire-and-forget — nothing awaits inside
/// [build], and a stage's completion explicitly re-runs its downstream
/// stage, since self-mutation doesn't re-invoke [build] and nothing here
/// watches [clusterDisplayPostsProvider] (cycle — see the library doc).
class ClusterMediaCacheNotifier extends Notifier<ClusterMediaCacheState> {
  ClusterMediaCacheNotifier({
    this.thumbnailRetryAfter = kDefaultThumbnailRetryAfter,
    DateTime Function()? clock,
    this.previewImageCacheCap = kPreviewImageCacheCap,
  }) : _clock = clock ?? DateTime.now;

  // Inputs captured from the last build() pass, so a fetch/compose
  // completion callback can re-run a downstream stage without an external
  // rebuild to react to.
  List<MarkerCluster> _lastSelection = const [];
  Map<String, Post> _lastDisplayPosts = const {};
  Map<String, String> _lastStickyLeaders = const {};
  List<Post> _lastPagedPosts = const [];
  ({double lat, double lng})? _lastPos;
  NearPointColumns? _near;

  // ── snippets ──────────────────────────────────────────────────────────
  final Set<String> _fetchedSnippetIds = {};
  final Set<String> _pendingSnippetIds = {};
  Map<String, Post> _snippets = const {};

  /// The most recently kicked-off batch-fetch round — what
  /// [whenIdleSnippets] awaits.
  Future<void>? _snippetsInFlight;

  // ── thumbnails ────────────────────────────────────────────────────────
  final Duration thumbnailRetryAfter;
  final DateTime Function() _clock;
  final Set<String> _resolvedThumbnailKeys = {};

  /// Every key a fetch has ever been issued for, [_resolvedThumbnailKeys]'s
  /// measurement-only counterpart: that set is cleared of nothing, but it is
  /// only added to on success, so a second fetch of a key that once landed is
  /// invisible to it. Debug-only, and read only by [reloadProbe].
  final Set<String> _debugFetchedThumbnailKeys = {};

  final Map<String, DateTime> _thumbnailFailedAt = {};
  final Map<String, Future<void>> _pendingThumbnailFetches = {};
  Map<String, Uint8List> _thumbnails = const {};

  /// Summed length of every cached thumbnail — the gauge value
  /// [memoryProbeProvider] reports under `clusterThumbnailCacheBytes`.
  int get totalThumbnailCacheBytes =>
      _thumbnails.values.fold(0, (sum, bytes) => sum + bytes.lengthInBytes);

  // ── preview images ───────────────────────────────────────────────────
  final int previewImageCacheCap;

  /// Retained posts' source bytes in recency order — see
  /// [ClusterMediaCacheState] and [composeImages] for the retention story.
  final LinkedHashMap<String, Uint8List> _lastImageInputs = LinkedHashMap();
  final Map<String, Future<void>> _pendingImageComposes = {};
  Map<String, ui.Image> _images = const {};
  bool _flushScheduled = false;

  /// Running resident-pixel-byte estimate for [_images] (width*height*4 per
  /// entry), maintained incrementally on every insert/forget so
  /// [markerProfiler]'s `media_cache_size` event never has to walk the
  /// cache to report it. A [ui.Image] already carries its own width/height,
  /// so this needs no side map of per-key sizes -- just the running sum.
  int _imageBytesTotal = 0;

  /// The point set [_lastImageInputs]/[_images] were composed against —
  /// compared by identity, exactly as the clustering pass compares its own.
  NearPointColumns? _lastNear;

  /// Why each dropped post's cached input went, held until that post is
  /// composed again so the recompose can be attributed to the drop that
  /// caused it. Debug-only, and read only by [reloadProbe].
  final Map<String, RecomposeCause> _debugDropCauses = {};

  @override
  ClusterMediaCacheState build() {
    if (settleProfiler.enabled) {
      ref
          .read(memoryProbeProvider)
          .registerGauge(
            'clusterThumbnailCacheBytes',
            () => totalThumbnailCacheBytes,
          );
    }

    _lastSelection = ref.watch(clusterPreviewSelectionProvider);
    _lastPos = ref.watch(locationLastKnownProvider);
    _near = ref.watch(mapDataProvider.select((s) => s.near));
    _lastStickyLeaders = ref.watch(
      focalCoordinatorProvider.select((s) => s.stickyLeaders),
    );
    _lastPagedPosts = ref.watch(postsPagedProvider).value?.posts ?? const [];

    _recomputeDisplayPosts();
    fetchSnippets();
    fetchThumbnails();
    composeImages();

    return _state();
  }

  ClusterMediaCacheState _state() => ClusterMediaCacheState(
    snippets: _snippets,
    thumbnails: _thumbnails,
    previewImages: _images,
  );

  void _recomputeDisplayPosts() {
    _lastDisplayPosts = resolveClusterDisplayPosts(
      selection: _lastSelection,
      seedPosts: _snippets,
      stickyLeaders: _lastStickyLeaders,
      pagedPosts: _lastPagedPosts,
    );
  }

  // ── Snippets ─────────────────────────────────────────────────────────
  //
  // Background prefetch: whenever the selection changes, fetch the seed
  // Post objects for any of its seeds not yet in the cache (or already in
  // flight). Cache is additive — entries are never evicted mid-session.
  // Commits incrementally, batch by batch: a later selection change can add
  // ids while an earlier round is still fetching, so a batch's ids are
  // marked fetched only once their posts actually land in [_snippets].

  /// Kicks off fetches for the last-seen selection's seed ids not yet
  /// cached or in flight. Non-underscore and overridable so a test can stub
  /// this one stage while keeping the others' real behaviour — the same
  /// reason [AuthNotifier.persistTokens] skips the leading underscore.
  void fetchSnippets() {
    final pos = _lastPos;
    if (pos == null || _lastSelection.isEmpty) return;
    final seedIds = {for (final c in _lastSelection) c.leader.id};
    final missing = seedIds
        .difference(_fetchedSnippetIds)
        .difference(_pendingSnippetIds)
        .toList();
    if (missing.isEmpty) return;
    _pendingSnippetIds.addAll(missing);
    _snippetsInFlight = _fetchSnippetBatches(missing, pos);
  }

  Future<void> _fetchSnippetBatches(
    List<String> missing,
    ({double lat, double lng}) pos,
  ) async {
    for (final batch in _chunks(missing, _kSnippetBatchSize)) {
      final (posts, _) = await ref
          .read(clusterSnippetsApiProvider)
          .getPostsByIds(batch, lat: pos.lat, lng: pos.lng);
      if (!ref.mounted) return;
      _pendingSnippetIds.removeAll(batch);
      if (posts.isEmpty) continue;
      // Re-read _snippets rather than carry a snapshot across the await
      // above: an overlapping fetch round (a newer selection) may have
      // committed its own batches in the meantime, and basing this merge on
      // a stale copy would erase them.
      final mutable = Map<String, Post>.from(_snippets)
        ..addEntries(posts.map((post) => MapEntry(post.id, post)));
      _snippets = Map.unmodifiable(mutable);
      _fetchedSnippetIds.addAll(posts.map((post) => post.id));
      _onSnippetsChanged();
    }
  }

  /// New snippets resolve into more display posts; re-run the downstream
  /// stages so a newly-resolvable post's thumbnail/image start fetching.
  void _onSnippetsChanged() {
    _recomputeDisplayPosts();
    fetchThumbnails();
    composeImages();
    state = _state();
  }

  /// Test seam: seeds snippet posts directly, bypassing the network, then
  /// re-runs the downstream stages exactly as a real fetch's completion
  /// would.
  @visibleForTesting
  void debugSeedSnippets(Map<String, Post> posts) {
    _snippets = {..._snippets, ...posts};
    _fetchedSnippetIds.addAll(posts.keys);
    _onSnippetsChanged();
  }

  // ── Thumbnails ───────────────────────────────────────────────────────
  //
  // Fetches uncached thumb bytes for every display post's media keys —
  // sticky leaders included, not just cluster seeds. Additive, keyed by
  // media key, never evicted mid-session; a failed key retries on the next
  // attempt at least [thumbnailRetryAfter] after the failure.

  /// Non-underscore for the same reason as [fetchSnippets].
  void fetchThumbnails() {
    for (final cluster in _lastSelection) {
      final post = _lastDisplayPosts[cluster.leader.id];
      if (post == null) continue;
      final image = post.image;
      if (image != null) _maybeFetchThumbnail(image, MediaVariant.postThumb);
      final avatar = post.avatar;
      if (avatar != null) {
        _maybeFetchThumbnail(avatar, MediaVariant.avatarThumb);
      }
    }
  }

  void _maybeFetchThumbnail(SignedMedia media, MediaVariant variant) {
    final key = media.key;
    if (_resolvedThumbnailKeys.contains(key)) {
      markerProfiler.recordMediaCache(hit: true);
      return;
    }
    if (_pendingThumbnailFetches.containsKey(key)) return;
    final failedAt = _thumbnailFailedAt[key];
    if (failedAt != null &&
        _clock().difference(failedAt) < thumbnailRetryAfter) {
      return;
    }
    markerProfiler.recordMediaCache(hit: false);
    _pendingThumbnailFetches[key] = _fetchThumbnail(media, variant);
  }

  Future<void> _fetchThumbnail(SignedMedia media, MediaVariant variant) async {
    if (settleProfiler.enabled) settleProfiler.recordThumbnailFetch();
    final key = media.key;
    if (reloadProbe.enabled) {
      reloadProbe.recordThumbnailFetch(
        key,
        refetch: !_debugFetchedThumbnailKeys.add(key),
      );
    }
    // A key with a failure behind it is a second attempt at the same bytes,
    // which reads differently from a first request in a run's request rate.
    markerProfiler.recordMediaRequest(
      _thumbnailFailedAt.containsKey(key) ? MediaPhase.retry : MediaPhase.start,
    );
    try {
      final bytes = await ref
          .read(clusterThumbnailApiProvider)
          .fetchBytes(media, variant);
      if (!ref.mounted) return;
      markerProfiler.recordMediaRequest(
        MediaPhase.done,
        bytes: bytes.lengthInBytes,
      );
      _resolvedThumbnailKeys.add(key);
      _thumbnailFailedAt.remove(key);
      _thumbnails = {..._thumbnails, key: bytes};
      _onThumbnailsChanged();
    } catch (_) {
      // Leaves the marker in its loading state — no bytes cached; the
      // failure timestamp holds retries off until thumbnailRetryAfter has
      // passed.
      _thumbnailFailedAt[key] = _clock();
    } finally {
      _pendingThumbnailFetches.remove(key);
    }
  }

  /// A newly fetched thumbnail may make its post decodable. Nothing
  /// external sits between thumbnails and preview images the way
  /// [clusterDisplayPostsProvider] does for snippets (see the class doc),
  /// so this stage is re-run explicitly rather than via a watch bouncing
  /// back.
  void _onThumbnailsChanged() {
    composeImages();
    state = _state();
  }

  /// Test seam: merges thumbnail bytes directly, bypassing the network,
  /// then re-runs composition exactly as a real fetch's completion would.
  @visibleForTesting
  void debugSeedThumbnails(Map<String, Uint8List> bytes) {
    _thumbnails = {..._thumbnails, ...bytes};
    _onThumbnailsChanged();
  }

  // ── Preview images ───────────────────────────────────────────────────
  //
  // Decodes the preview bitmap for every photo-form post in the selection.
  // Bitmaps outlive selection — decoding is the expensive part, holding the
  // finished image is cheap — bounded by the point set (an entry goes when
  // its post leaves it) and [previewImageCacheCap] as a backstop that
  // should never fire. Publishes at most once per frame: a finished decode
  // merges into [_images] immediately, but the first pending completion
  // schedules a flush that publishes once, at the start of the next frame,
  // and later completions ride the same flush.

  /// Non-underscore for the same reason as [fetchSnippets].
  void composeImages() {
    if (!identical(_near, _lastNear)) {
      final previousNear = _lastNear;
      _lastNear = _near;
      final present = _near?.ids.toSet() ?? const {};
      final stale = _lastImageInputs.keys
          .where((id) => !present.contains(id))
          .toSet();
      if (reloadProbe.enabled) {
        final contentEqual = _sameIdSequence(previousNear, _near);
        reloadProbe.recordPointSetSwap(
          contentEqual: contentEqual,
          forgotten: stale.length,
        );
        final cause = contentEqual
            ? RecomposeCause.pointSetChurn
            : RecomposeCause.pointSetChange;
        for (final id in stale) {
          _debugDropCauses[id] = cause;
        }
      }
      _forgetImages(stale, MediaCacheSizeCause.clear);
    }

    for (final cluster in _lastSelection) {
      final id = cluster.leader.id;
      final post = _lastDisplayPosts[id];
      if (post == null || post.postType == PostType.textOnly) continue;
      final bytes = post.image != null ? _thumbnails[post.image!.key] : null;
      // No bytes yet: nothing to decode, and no entry here is exactly what
      // makes the card render its skeleton.
      if (bytes == null) continue;

      final previous = _lastImageInputs.remove(id);
      // Reinserted whether or not anything changed: being selected is the
      // use that refreshes recency.
      _lastImageInputs[id] = bytes;
      if (identical(previous, bytes)) continue;
      if (reloadProbe.enabled) {
        reloadProbe.recordRecompose(
          previous != null
              ? RecomposeCause.bytesChanged
              : _debugDropCauses.remove(id) ?? RecomposeCause.first,
          id,
        );
      }
      _pendingImageComposes[id] = _compose(id, bytes);
    }

    _evictImageOverflow();
  }

  Future<void> _compose(String id, Uint8List bytes) async {
    if (settleProfiler.enabled) settleProfiler.recordCompositionStarted();
    final stopwatch = settleProfiler.enabled || markerProfiler.running
        ? (Stopwatch()..start())
        : null;
    try {
      final image = await decodeMarkerPhoto(bytes);
      if (stopwatch != null) {
        final decodeMs = stopwatch.elapsedMicroseconds / 1000;
        settleProfiler.recordComposition(decodeMs);
        markerProfiler.recordDecode(decodeMs);
      }
      if (!ref.mounted) return;
      // The post's bytes may have changed (or the post left the point set
      // entirely) while this decoded; a superseded result must never land,
      // whichever future finishes first.
      if (!identical(_lastImageInputs[id], bytes)) return;
      final previous = _images[id];
      if (previous != null) {
        _imageBytesTotal -= previous.width * previous.height * 4;
      }
      _imageBytesTotal += image.width * image.height * 4;
      _images = {..._images, id: image};
      markerProfiler.recordMediaCacheSize(
        entries: _images.length,
        bytes: _imageBytesTotal,
        cause: MediaCacheSizeCause.insert,
      );
      _scheduleFlush();
    } catch (_) {
      // Leaves the post's prior bitmap (or none) in place rather than
      // crashing on a decode failure from corrupt fetched bytes.
    } finally {
      _pendingImageComposes.remove(id);
    }
  }

  void _scheduleFlush() {
    if (_flushScheduled) return;
    _flushScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _flushScheduled = false;
      // The provider may have been disposed between scheduling and this
      // frame (e.g. navigating away mid-settle).
      if (!ref.mounted) return;
      state = _state();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Drops [ids] from the cache; [cause] is which `media_cache_size` bucket
  /// this call reports as -- [MediaCacheSizeCause.evict] from the overflow
  /// backstop below, [MediaCacheSizeCause.clear] from [composeImages]'s
  /// point-set-driven forget (a bulk drop reads the same whether it takes
  /// the whole retained set or only part of it).
  void _forgetImages(Set<String> ids, MediaCacheSizeCause cause) {
    if (ids.isEmpty) return;
    _lastImageInputs.removeWhere((id, _) => ids.contains(id));
    for (final id in ids) {
      final image = _images[id];
      if (image != null) _imageBytesTotal -= image.width * image.height * 4;
    }
    _images = {
      for (final entry in _images.entries)
        if (!ids.contains(entry.key)) entry.key: entry.value,
    };
    markerProfiler.recordMediaCacheSize(
      entries: _images.length,
      bytes: _imageBytesTotal,
      cause: cause,
    );
  }

  /// One event per evicted image (this loop's own [_forgetImages] call is
  /// one entry at a time), so a run's `media_cache_size`/evict count is a
  /// direct read of how many images the cap forced out.
  void _evictImageOverflow() {
    while (_lastImageInputs.length > previewImageCacheCap) {
      final oldest = _lastImageInputs.keys.first;
      if (reloadProbe.enabled) {
        _debugDropCauses[oldest] = RecomposeCause.lruEvict;
      }
      _forgetImages({oldest}, MediaCacheSizeCause.evict);
    }
  }

  /// Test seam: seeds decoded bitmaps directly, bypassing the fetch/decode
  /// pipeline entirely — for tests of a downstream consumer that only care
  /// that some bitmap reached the cache, not how it got there.
  @visibleForTesting
  void debugSeedPreviewImages(Map<String, ui.Image> images) {
    // Keeps _imageBytesTotal accurate even for this bypass, so a later real
    // eviction/forget touching a debug-seeded entry still reports a correct
    // running total rather than drifting from it.
    for (final entry in images.entries) {
      final previous = _images[entry.key];
      if (previous != null) {
        _imageBytesTotal -= previous.width * previous.height * 4;
      }
      _imageBytesTotal += entry.value.width * entry.value.height * 4;
    }
    _images = {..._images, ...images};
    state = _state();
  }

  // ── Test escape hatches ──────────────────────────────────────────────

  /// Awaits the most recently kicked-off snippet batch-fetch round.
  Future<void> whenIdleSnippets() => _snippetsInFlight ?? Future.value();

  /// Awaits every thumbnail fetch in flight at the moment of the call.
  Future<void> whenIdleThumbnails() =>
      Future.wait(_pendingThumbnailFetches.values.toList());

  /// Awaits every decode in flight at the moment of the call, then
  /// publishes — the escape hatch tests use to settle fire-and-forget
  /// decodes and read [state] without pumping a frame for the deferred
  /// flush. Any flush still scheduled after this fires later regardless; it
  /// republishes the same images, which is a no-op.
  Future<void> whenIdleImages() async {
    await Future.wait(_pendingImageComposes.values.toList());
    state = _state();
  }
}

final clusterMediaCacheProvider =
    NotifierProvider<ClusterMediaCacheNotifier, ClusterMediaCacheState>(
      ClusterMediaCacheNotifier.new,
      name: 'clusterMediaCache',
    );

/// Whether two point sets carry the same ids in the same order. Ids are the
/// only thing [ClusterMediaCacheNotifier.composeImages] reads a point set
/// for, so two sets agreeing here cannot differ in anything the preview-image
/// cache depends on — a swap between them is pure instance churn. Deliberately
/// cheaper than a full column comparison: a score-only patch hands back the
/// very same id list, and otherwise this is one string-list walk rather than a
/// scan of every typed-data column. Measurement only.
bool _sameIdSequence(NearPointColumns? a, NearPointColumns? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  if (identical(a.ids, b.ids)) return true;
  if (a.ids.length != b.ids.length) return false;
  for (var i = 0; i < a.ids.length; i++) {
    if (a.ids[i] != b.ids[i]) return false;
  }
  return true;
}

Iterable<List<T>> _chunks<T>(List<T> list, int size) sync* {
  for (var i = 0; i < list.length; i += size) {
    yield list.sublist(i, (i + size).clamp(0, list.length));
  }
}
