/// The cluster-thumbnail API seam: fetches thumbnail-variant bytes for a
/// media key. The cache that calls it lives in
/// `cluster_media_cache_provider.dart`
/// (`ClusterMediaCacheNotifier.fetchThumbnails`) — a separate byte-level
/// seam from [ClusterSnippetsApi] and production media resolution so byte
/// fetches are injectable independently in tests (different call
/// histories, different fakes).
library;

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/signed_media.dart';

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
