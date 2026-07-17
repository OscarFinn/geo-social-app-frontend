/// Resolves signed media to an [ImageProvider], with a dev-only placeholder
/// path for working on photo UI before the media pipeline has real content.
library;

import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/signed_media.dart';
import 'media_paths.dart';

/// The single seam every photo render site resolves images through, so an
/// `.env` override can swap production network loads for local placeholder
/// files without touching call sites.
final postImageResolverProvider = Provider<
    ImageProvider Function(SignedMedia media, MediaVariant variant)>(
  (ref) {
    final placeholderDir = _placeholderPhotosDir();
    if (placeholderDir == null) return _productionResolve;
    final resolver = PlaceholderPostImageResolver(placeholderDir);
    return resolver.resolve;
  },
  name: 'postImageResolver',
);

/// Reads the placeholder-photos override from `.env`: active only when
/// `USE_PLACEHOLDERS` is `'true'` and `PLACEHOLDER_PHOTOS_DIR` names a
/// folder of sample images, letting photo UI work proceed before the media
/// pipeline has real content. The folder is gitignored and host-local — the
/// simulator shares the host filesystem, so this works there unmodified.
/// Uninitialised dotenv (as in widget tests and tools) is treated as unset
/// rather than thrown. Deliberately not gated on build mode: release builds
/// on the simulator (e.g. camera testing) must still be able to use
/// placeholders, and on real devices/production the directory simply
/// doesn't exist, so [PlaceholderPostImageResolver] falls back to the
/// network path on its own.
String? _placeholderPhotosDir() {
  if (!dotenv.isInitialized) return null;
  if (dotenv.maybeGet('USE_PLACEHOLDERS') != 'true') return null;
  final dir = dotenv.maybeGet('PLACEHOLDER_PHOTOS_DIR');
  return (dir == null || dir.isEmpty) ? null : dir;
}

ImageProvider _productionResolve(SignedMedia media, MediaVariant variant) =>
    CachedNetworkImageProvider(
      mediaVariantUrl(media.key, variant),
      headers: {'X-Media-Token': media.token},
    );

/// Maps signed media to local files in [directory] for dev builds.
///
/// Kept independent of the `.env` lookup in [_placeholderPhotosDir] so it is
/// unit-testable with an injected directory path.
class PlaceholderPostImageResolver {
  PlaceholderPostImageResolver(this.directory);

  final String directory;

  static const _imageExtensions = {'.jpg', '.jpeg', '.png', '.webp'};

  /// One file listing per variant directory, kept for the resolver's
  /// lifetime — the placeholder tree doesn't change underneath a running app.
  final Map<String, List<File>> _variantDirCache = {};

  /// Resolves [media] at [variant] to a local placeholder file: an exact
  /// same-relative-path match (placeholder files mirror the production
  /// layout) wins; otherwise a stable hash pick spreads keys across the
  /// files in that same variant's directory, so a thumb request always lands
  /// on a thumb asset. Falls back to the network if the variant directory is
  /// missing or has no usable images, so the dev flag never breaks a build
  /// that lacks the folder.
  ImageProvider resolve(SignedMedia media, MediaVariant variant) {
    final relativePath = mediaVariantPath(media.key, variant);
    final exact = File('$directory/$relativePath');
    if (exact.existsSync()) return FileImage(exact);

    final variantDir = _dirname(relativePath);
    final files = _variantDirCache.putIfAbsent(
      variantDir,
      () => _listImageFiles('$directory/$variantDir'),
    );
    if (files.isEmpty) return _productionResolve(media, variant);

    return FileImage(files[media.key.hashCode.abs() % files.length]);
  }

  List<File> _listImageFiles(String dirPath) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return const [];
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => _imageExtensions.contains(_extension(f.path)))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  static String _dirname(String path) {
    final idx = path.lastIndexOf('/');
    return idx == -1 ? '' : path.substring(0, idx);
  }

  static String _extension(String path) {
    final dot = path.lastIndexOf('.');
    return dot == -1 ? '' : path.substring(dot).toLowerCase();
  }
}
