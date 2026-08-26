/// Resolves signed media to an [ImageProvider], with a dev-only placeholder
/// path for working on photo UI before the media pipeline has real content.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/network/health.dart';
import 'media_paths.dart';

const _placeholderRoot = 'assets/placeholder-photos/';

/// The bundle's asset manifest, loaded once and shared by
/// [postImageResolverProvider] to check whether the dev placeholder tree was
/// bundled into this build.
final mediaAssetManifestProvider = FutureProvider<AssetManifest>(
  (ref) => AssetManifest.loadFromAssetBundle(rootBundle),
  name: 'mediaAssetManifest',
);

/// The active placeholder resolver, or `null` when placeholders aren't in
/// play ([_placeholdersRequested] says no, manifest not yet loaded, or no
/// bundled placeholder assets). The shared production/placeholder decision:
/// [postImageResolverProvider] and any byte-level resolver key off this one
/// provider rather than each re-deriving it.
final mediaPlaceholderResolverProvider =
    Provider<PlaceholderPostImageResolver?>((ref) {
      if (!_placeholdersRequested(ref)) return null;

      final manifest = ref.watch(mediaAssetManifestProvider).value;
      if (manifest == null) return null;

      final placeholderKeys = manifest
          .listAssets()
          .where((key) => key.startsWith(_placeholderRoot))
          .toList();
      if (placeholderKeys.isEmpty) return null;

      return PlaceholderPostImageResolver(placeholderKeys);
    }, name: 'mediaPlaceholderResolver');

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
      final placeholder = ref.watch(mediaPlaceholderResolverProvider);
      return placeholder == null ? _productionResolve : placeholder.resolve;
    }, name: 'postImageResolver');

/// Whether placeholders are requested, per `.env`'s `USE_PLACEHOLDERS` and —
/// when that's unset — the db kind [networkHealthProvider] last saw reported
/// by `/health`:
///
/// | `USE_PLACEHOLDERS` | server db kind | placeholders? |
/// |---|---|---|
/// | `'true'` | any | yes |
/// | `'false'` | any | no |
/// | unset | `prod` | no |
/// | unset | `dev` | yes |
/// | unset | unknown (no response yet / old backend / unreachable) | yes |
///
/// Unknown defaults to placeholders — the failure direction that can never
/// fire a real Cloudflare request against a dev database. Uninitialised
/// dotenv (as in widget tests and tools) is treated as unset rather than
/// thrown.
/// Deliberately not gated on build mode: release builds on the simulator
/// (e.g. camera testing) must still be able to use placeholders, and on real
/// devices/production the asset tree simply isn't bundled, so
/// [postImageResolverProvider] falls back to the network path on its own.
bool _placeholdersRequested(Ref ref) {
  final override = dotenv.isInitialized
      ? dotenv.maybeGet('USE_PLACEHOLDERS')
      : null;
  if (override == 'true') return true;
  if (override == 'false') return false;

  return ref.watch(networkHealthProvider).dbKind != kDbKindProd;
}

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
    final key = resolveAssetKey(media, variant);
    return key == null ? _productionResolve(media, variant) : AssetImage(key);
  }

  /// The placeholder asset key [resolve] would use for [media] at [variant],
  /// or `null` when the variant directory has no usable assets — the shared
  /// decision a byte-level resolver reuses instead of duplicating the
  /// exact-match/hash-pick logic above.
  String? resolveAssetKey(SignedMedia media, MediaVariant variant) {
    final relativePath = mediaVariantPath(media.key, variant);
    final exactKey = '$_placeholderRoot$relativePath';
    if (manifestKeys.contains(exactKey)) return exactKey;

    final prefix = '$_placeholderRoot${_dirname(relativePath)}/';
    final candidates = _variantDirCache.putIfAbsent(
      prefix,
      () =>
          manifestKeys.where((key) => key.startsWith(prefix)).toList()..sort(),
    );
    if (candidates.isEmpty) return null;

    return candidates[media.key.hashCode.abs() % candidates.length];
  }

  static String _dirname(String path) {
    final idx = path.lastIndexOf('/');
    return idx == -1 ? '' : path.substring(0, idx);
  }
}
