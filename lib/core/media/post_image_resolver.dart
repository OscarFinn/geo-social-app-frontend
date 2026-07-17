/// Resolves post-photo urls to an [ImageProvider], with a dev-only
/// placeholder path for working on photo UI before the media pipeline has
/// real content.
library;

import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Directory of local placeholder photos, set via
/// `--dart-define=PLACEHOLDER_PHOTOS=<path>`. Full-detent and chrome design
/// needs real-looking photos before the media pipeline has real content;
/// pointing this at a folder of sample images swaps every post-photo render
/// for a local file. The folder is gitignored and host-local — the simulator
/// shares the host filesystem, so this works there unmodified. Empty
/// (default) is production: real network images throughout.
const kPlaceholderPhotosDir = String.fromEnvironment('PLACEHOLDER_PHOTOS');

/// The single seam every post-photo render site resolves images through, so
/// [kPlaceholderPhotosDir] can swap production network loads for local
/// placeholder files without touching call sites.
final postImageResolverProvider = Provider<ImageProvider Function(String url)>(
  (ref) {
    if (kPlaceholderPhotosDir.isEmpty) {
      return (url) => CachedNetworkImageProvider(url);
    }
    final resolver = PlaceholderPostImageResolver(kPlaceholderPhotosDir);
    return resolver.resolve;
  },
  name: 'postImageResolver',
);

/// Maps post-photo urls to local files in [directory] for dev builds.
///
/// Kept independent of [kPlaceholderPhotosDir] so it is unit-testable with an
/// injected directory path.
class PlaceholderPostImageResolver {
  PlaceholderPostImageResolver(this.directory);

  final String directory;

  static const _imageExtensions = {'.jpg', '.jpeg', '.png', '.webp'};

  List<File>? _files;

  /// Resolves [url] to a local placeholder file: an exact basename match
  /// (placeholder files mirror the cloud key naming) wins; otherwise
  /// a stable hash pick spreads urls across the available files. Falls back
  /// to the network if [directory] is missing or has no usable images, so
  /// the dev flag never breaks a build that lacks the folder.
  ImageProvider resolve(String url) {
    final files = _files ??= _listImageFiles();
    if (files.isEmpty) return CachedNetworkImageProvider(url);

    final targetName = _basename(url);
    for (final file in files) {
      if (_basename(file.path) == targetName) return FileImage(file);
    }
    return FileImage(files[url.hashCode.abs() % files.length]);
  }

  List<File> _listImageFiles() {
    final dir = Directory(directory);
    if (!dir.existsSync()) return const [];
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => _imageExtensions.contains(_extension(f.path)))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  static String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    return normalized.substring(normalized.lastIndexOf('/') + 1);
  }

  static String _extension(String path) {
    final dot = path.lastIndexOf('.');
    return dot == -1 ? '' : path.substring(dot).toLowerCase();
  }
}
