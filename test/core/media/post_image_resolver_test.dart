import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/signed_media.dart';

void main() {
  const media = SignedMedia(key: 'posts/abc123.webp', token: 'tok_xyz');

  group('postImageResolverProvider — production (no dotenv init)', () {
    test('resolves to CachedNetworkImageProvider with the variant URL and token header', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final resolve = container.read(postImageResolverProvider);
      final provider = resolve(media, MediaVariant.postFull);

      expect(provider, isA<CachedNetworkImageProvider>());
      final cachedProvider = provider as CachedNetworkImageProvider;
      expect(
        cachedProvider.url,
        'https://media.joinpatina.app/posts/abc123.webp',
      );
      expect(cachedProvider.headers, {'X-Media-Token': 'tok_xyz'});
    });

    test('different variants map to different transform URLs', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final resolve = container.read(postImageResolverProvider);
      final provider = resolve(media, MediaVariant.postThumb) as CachedNetworkImageProvider;

      expect(
        provider.url,
        'https://media.joinpatina.app/cdn-cgi/image/width=256,height=256,fit=cover,format=auto/posts/abc123.webp',
      );
    });
  });

  group('postImageResolverProvider — .env driven placeholder gate', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('post_image_resolver_env_test');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      dotenv.clean();
    });

    test('USE_PLACEHOLDERS=true with a usable dir resolves to a local placeholder file', () {
      final match = File('${tempDir.path}/posts/abc123.webp');
      match.parent.createSync(recursive: true);
      match.writeAsBytesSync([0, 1, 2, 3]);

      dotenv.loadFromString(
        envString: 'USE_PLACEHOLDERS=true\nPLACEHOLDER_PHOTOS_DIR=${tempDir.path}\n',
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final resolve = container.read(postImageResolverProvider);
      final provider = resolve(media, MediaVariant.postFull);

      expect(provider, isA<FileImage>());
      expect((provider as FileImage).file.path, match.path);
    });

    test('USE_PLACEHOLDERS=false falls back to production even with a usable dir', () {
      dotenv.loadFromString(
        envString: 'USE_PLACEHOLDERS=false\nPLACEHOLDER_PHOTOS_DIR=${tempDir.path}\n',
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final resolve = container.read(postImageResolverProvider);
      final provider = resolve(media, MediaVariant.postFull);

      expect(provider, isA<CachedNetworkImageProvider>());
    });

    test('missing PLACEHOLDER_PHOTOS_DIR falls back to production', () {
      dotenv.loadFromString(envString: 'USE_PLACEHOLDERS=true\n');

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final resolve = container.read(postImageResolverProvider);
      final provider = resolve(media, MediaVariant.postFull);

      expect(provider, isA<CachedNetworkImageProvider>());
    });

    test('USE_PLACEHOLDERS=true with a PLACEHOLDER_PHOTOS_DIR that does not exist on disk falls back to production', () {
      // Mirrors a real device/production install, where the local
      // placeholder-photos folder was never checked out.
      dotenv.loadFromString(
        envString: 'USE_PLACEHOLDERS=true\nPLACEHOLDER_PHOTOS_DIR=${tempDir.path}/does-not-exist\n',
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final resolve = container.read(postImageResolverProvider);
      final provider = resolve(media, MediaVariant.postFull);

      expect(provider, isA<CachedNetworkImageProvider>());
    });
  });

  group('PlaceholderPostImageResolver', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('placeholder_photos_test');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
    });

    File writeFile(String relativePath) {
      final file = File('${tempDir.path}/$relativePath');
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync([0, 1, 2, 3]);
      return file;
    }

    test('exact same-path match wins: postFull mirrors the master path directly', () {
      final match = writeFile('posts/abc123.webp');

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      final image = resolver.resolve(media, MediaVariant.postFull);

      expect(image, isA<FileImage>());
      expect((image as FileImage).file.path, match.path);
    });

    test('exact same-path match wins: postThumb mirrors the transform directory', () {
      final match = writeFile(
        'cdn-cgi/image/width=256,height=256,fit=cover,format=auto/posts/abc123.webp',
      );

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      final image = resolver.resolve(media, MediaVariant.postThumb);

      expect(image, isA<FileImage>());
      expect((image as FileImage).file.path, match.path);
    });

    test('no exact match: falls back to a deterministic hash pick within the same variant directory', () {
      writeFile('posts/1.webp');
      writeFile('posts/2.webp');
      writeFile('posts/3.webp');

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      const noMatchMedia = SignedMedia(key: 'posts/no-match-key.webp', token: 'tok');

      final first = resolver.resolve(noMatchMedia, MediaVariant.postFull) as FileImage;
      final second = resolver.resolve(noMatchMedia, MediaVariant.postFull) as FileImage;

      expect(first.file.path, second.file.path);
      expect(first.file.path, startsWith('${tempDir.path}/posts/'));
    });

    test('hash fallback only considers files in the matching variant directory', () {
      // A thumb request must never resolve into the postFull masters directory.
      writeFile('posts/1.webp');
      writeFile('cdn-cgi/image/width=256,height=256,fit=cover,format=auto/posts/thumb.webp');

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      const noMatchMedia = SignedMedia(key: 'posts/no-match-key.webp', token: 'tok');

      final image = resolver.resolve(noMatchMedia, MediaVariant.postThumb) as FileImage;

      expect(
        image.file.path,
        '${tempDir.path}/cdn-cgi/image/width=256,height=256,fit=cover,format=auto/posts/thumb.webp',
      );
    });

    test('different keys spread across at least two distinct files in the variant directory', () {
      writeFile('posts/a.webp');
      writeFile('posts/b.webp');
      writeFile('posts/c.webp');

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      final resolvedPaths = List.generate(8, (i) => 'posts/key-$i.webp')
          .map((key) => (resolver.resolve(
                SignedMedia(key: key, token: 'tok'),
                MediaVariant.postFull,
              ) as FileImage)
              .file
              .path)
          .toSet();

      expect(resolvedPaths.length, greaterThanOrEqualTo(2));
    });

    test('missing variant directory falls back to the production provider', () {
      final resolver = PlaceholderPostImageResolver(tempDir.path);

      final image = resolver.resolve(media, MediaVariant.postFull);

      expect(image, isA<CachedNetworkImageProvider>());
      final cachedProvider = image as CachedNetworkImageProvider;
      expect(cachedProvider.url, 'https://media.joinpatina.app/posts/abc123.webp');
      expect(cachedProvider.headers, {'X-Media-Token': 'tok_xyz'});
    });

    test('empty variant directory falls back to the production provider', () {
      Directory('${tempDir.path}/posts').createSync(recursive: true);
      final resolver = PlaceholderPostImageResolver(tempDir.path);

      final image = resolver.resolve(media, MediaVariant.postFull);

      expect(image, isA<CachedNetworkImageProvider>());
    });

    test('non-image files in the directory are ignored', () {
      writeFile('posts/notes.txt');
      final only = writeFile('posts/only.webp');

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      const noMatchMedia = SignedMedia(key: 'posts/anything.webp', token: 'tok');
      final image = resolver.resolve(noMatchMedia, MediaVariant.postFull) as FileImage;

      expect(image.file.path, only.path);
    });

    test('missing root directory falls back to the production provider', () {
      final resolver = PlaceholderPostImageResolver('${tempDir.path}/does-not-exist');

      final image = resolver.resolve(media, MediaVariant.postFull);

      expect(image, isA<CachedNetworkImageProvider>());
    });
  });
}
