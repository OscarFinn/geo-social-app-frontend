/// Resolves signed media to an [ImageProvider], with a dev-only placeholder
/// path for working on photo UI before the media pipeline has real content.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/signed_media.dart';
import 'media_paths.dart';

const _placeholderRoot = 'assets/placeholder-photos/';

/// The bundle's asset manifest, loaded once and shared by
/// [postImageResolverProvider] to check whether the dev placeholder tree was
/// bundled into this build.
final assetManifestProvider = FutureProvider<AssetManifest>(
  (ref) => AssetManifest.loadFromAssetBundle(rootBundle),
  name: 'assetManifest',
);

/// The single seam every photo render site resolves images through, so an
/// `.env` override can swap production network loads for local placeholder
/// assets without touching call sites.
///
/// The placeholder branch only activates once the asset manifest has
/// resolved and actually contains bundled placeholder assets — a startup
/// frame or two, or a checkout without the gitignored `assets/placeholder-photos/`
/// folder, both fall back to production rather than throwing.
final postImageResolverProvider =
    Provider<ImageProvider Function(SignedMedia media, MediaVariant variant)>((
      ref,
    ) {
      if (!_placeholdersRequested()) return _productionResolve;

      final manifest = ref.watch(assetManifestProvider).value;
      if (manifest == null) return _productionResolve;

      final placeholderKeys = manifest
          .listAssets()
          .where((key) => key.startsWith(_placeholderRoot))
          .toList();
      if (placeholderKeys.isEmpty) return _productionResolve;

      return PlaceholderPostImageResolver(placeholderKeys).resolve;
    }, name: 'postImageResolver');

/// Reads the placeholder-photos override from `.env`: requested only when
/// `USE_PLACEHOLDERS` is `'true'`. Uninitialised dotenv (as in widget tests
/// and tools) is treated as unset rather than thrown. Deliberately not gated
/// on build mode: release builds on the simulator (e.g. camera testing) must
/// still be able to use placeholders, and on real devices/production the
/// asset tree simply isn't bundled, so [postImageResolverProvider] falls
/// back to the network path on its own.
bool _placeholdersRequested() =>
    dotenv.isInitialized && dotenv.maybeGet('USE_PLACEHOLDERS') == 'true';

ImageProvider _productionResolve(SignedMedia media, MediaVariant variant) =>
    CachedNetworkImageProvider(
      mediaVariantUrl(media.key, variant),
      headers: {'X-Media-Token': media.token},
    );

/// Maps signed media to bundled placeholder assets for dev builds.
///
/// Kept independent of the dotenv/manifest lookups in
/// [postImageResolverProvider] so it is unit-testable against a plain key
/// list.
class PlaceholderPostImageResolver {
  PlaceholderPostImageResolver(this.manifestKeys);

  final List<String> manifestKeys;

  /// One key listing per variant directory, kept for the resolver's
  /// lifetime — the placeholder tree doesn't change underneath a running app.
  final Map<String, List<String>> _variantDirCache = {};

  /// Resolves [media] at [variant] to a bundled placeholder asset: an exact
  /// same-relative-path match (placeholder assets mirror the production
  /// layout) wins; otherwise a stable hash pick spreads keys across the
  /// assets in that same variant's directory, so a thumb request always
  /// lands on a thumb asset. Falls back to the network if the variant
  /// directory has no usable assets, so the dev flag never breaks a build
  /// whose manifest doesn't cover that variant.
  ImageProvider resolve(SignedMedia media, MediaVariant variant) {
    final relativePath = mediaVariantPath(media.key, variant);
    final exactKey = '$_placeholderRoot$relativePath';
    if (manifestKeys.contains(exactKey)) return AssetImage(exactKey);

    final prefix = '$_placeholderRoot${_dirname(relativePath)}/';
    final candidates = _variantDirCache.putIfAbsent(
      prefix,
      () =>
          manifestKeys.where((key) => key.startsWith(prefix)).toList()..sort(),
    );
    if (candidates.isEmpty) return _productionResolve(media, variant);

    return AssetImage(candidates[media.key.hashCode.abs() % candidates.length]);
  }

  static String _dirname(String path) {
    final idx = path.lastIndexOf('/');
    return idx == -1 ? '' : path.substring(0, idx);
  }
}
