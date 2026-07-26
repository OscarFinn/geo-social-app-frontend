import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/observability/memory_probe_provider.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import './cluster_snippets_provider.dart';
import './preview_selection_provider.dart';

/// Byte-level fetch seam for preview thumbnails. Separate from
/// [ClusterSnippetsApi] and the production media resolution so byte fetches
/// are injectable independently in tests (different call histories,
/// different fakes).
abstract class ClusterThumbnailApi {
  Future<Uint8List> fetchBytes(SignedMedia media, MediaVariant variant);
}

/// Fetches [variant] bytes for [media]: a bundled placeholder asset when
/// [PlaceholderPostImageResolver] resolves one — sharing the exact
/// production/placeholder decision [postImageResolverProvider] makes, via
/// [activePlaceholderResolverProvider] — otherwise the production URL. Uses a
/// bare [Dio] rather than the app's shared client, since the shared client's
/// interceptor attaches the API's own bearer token, which the media host
/// neither expects nor should receive; the media token travels as
/// `X-Media-Token` instead, matching [postImageResolverProvider]'s network path.
class _HttpClusterThumbnailApi implements ClusterThumbnailApi {
  _HttpClusterThumbnailApi(this._placeholder);

  final PlaceholderPostImageResolver? _placeholder;
  final Dio _dio = Dio();

  @override
  Future<Uint8List> fetchBytes(SignedMedia media, MediaVariant variant) async {
    final assetKey = _placeholder?.resolveAssetKey(media, variant);
    if (assetKey != null) {
      final data = await rootBundle.load(assetKey);
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    }
    final response = await _dio.get<List<int>>(
      mediaVariantUrl(media.key, variant),
      options: Options(
        headers: {'X-Media-Token': media.token},
        responseType: ResponseType.bytes,
      ),
    );
    return Uint8List.fromList(response.data!);
  }
}

final clusterThumbnailApiProvider = Provider<ClusterThumbnailApi>(
  (ref) =>
      _HttpClusterThumbnailApi(ref.watch(activePlaceholderResolverProvider)),
  name: 'clusterThumbnailApi',
);

/// How long a failed thumbnail fetch blanks its key before the next
/// selection rebuild may re-attempt it. Tunable.
const Duration kDefaultThumbnailRetryAfter = Duration(seconds: 15);

/// Background fetch: whenever [previewSelectionProvider]'s selected set
/// changes, fetches postThumb/avatarThumb bytes for any of its seeds' media
/// keys not yet cached. The cache is additive and keyed by media key —
/// entries are never evicted mid-session. A failed key is re-attempted by
/// the first rebuild at least [retryAfter] after the failure (rebuilds ride
/// selection changes, so retry cadence tracks camera activity rather than a
/// timer), and stays in its loading state until an attempt succeeds.
class ClusterThumbnailNotifier extends Notifier<Map<String, Uint8List>> {
  ClusterThumbnailNotifier({
    this.retryAfter = kDefaultThumbnailRetryAfter,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration retryAfter;
  final DateTime Function() _clock;

  final Set<String> _resolved = {};
  final Map<String, DateTime> _failedAt = {};
  final Map<String, Future<void>> _pending = {};
  Map<String, Uint8List> _bytes = const {};

  /// Summed length of every cached entry — the gauge value
  /// [memoryProbeProvider] reports under `clusterThumbnailCacheBytes`.
  int get totalCacheBytes =>
      _bytes.values.fold(0, (sum, bytes) => sum + bytes.lengthInBytes);

  @override
  Map<String, Uint8List> build() {
    if (settleProfiler.enabled) {
      ref
          .read(memoryProbeProvider)
          .registerGauge('clusterThumbnailCacheBytes', () => totalCacheBytes);
    }
    final selection = ref.watch(previewSelectionProvider);
    final posts = ref.watch(clusterSnippetsProvider).value ?? const {};

    for (final cluster in selection.selected) {
      final post = posts[cluster.seed.id];
      if (post == null) continue;
      final image = post.image;
      if (image != null) _maybeFetch(image, MediaVariant.postThumb);
      final avatar = post.avatar;
      if (avatar != null) _maybeFetch(avatar, MediaVariant.avatarThumb);
    }
    return _bytes;
  }

  void _maybeFetch(SignedMedia media, MediaVariant variant) {
    final key = media.key;
    if (_resolved.contains(key) || _pending.containsKey(key)) return;
    final failedAt = _failedAt[key];
    if (failedAt != null && _clock().difference(failedAt) < retryAfter) return;
    _pending[key] = _fetch(media, variant);
  }

  Future<void> _fetch(SignedMedia media, MediaVariant variant) async {
    if (settleProfiler.enabled) settleProfiler.recordThumbnailFetch();
    final key = media.key;
    try {
      final bytes = await ref
          .read(clusterThumbnailApiProvider)
          .fetchBytes(media, variant);
      if (!ref.mounted) return;
      _resolved.add(key);
      _failedAt.remove(key);
      _bytes = {..._bytes, key: bytes};
      state = _bytes;
    } catch (_) {
      // Leaves the marker in its loading state — no bytes cached; the
      // failure timestamp holds retries off until retryAfter has passed.
      _failedAt[key] = _clock();
    } finally {
      _pending.remove(key);
    }
  }

  /// Awaits every fetch in flight at the moment of the call — the escape
  /// hatch tests use to settle the notifier's fire-and-forget fetches before
  /// asserting on [state].
  Future<void> whenIdle() => Future.wait(_pending.values.toList());
}

final clusterThumbnailProvider =
    NotifierProvider<ClusterThumbnailNotifier, Map<String, Uint8List>>(
      ClusterThumbnailNotifier.new,
      name: 'clusterThumbnail',
    );
