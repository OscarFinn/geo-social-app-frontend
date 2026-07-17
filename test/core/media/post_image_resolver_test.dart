import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';

void main() {
  group('postImageResolverProvider', () {
    test('defaults (no dart-define) to CachedNetworkImageProvider for the given url', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final resolve = container.read(postImageResolverProvider);
      const url = 'https://media.joinpatina.app/some-key.jpg';

      expect(resolve(url), isA<CachedNetworkImageProvider>());
      expect(resolve(url), equals(const CachedNetworkImageProvider(url)));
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

    File writeFile(String name) {
      final file = File('${tempDir.path}/$name');
      file.writeAsBytesSync([0, 1, 2, 3]);
      return file;
    }

    test('exact basename match wins over hash spread', () {
      writeFile('a.png');
      final match = writeFile('b.png');
      writeFile('c.png');

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      final image = resolver.resolve('https://media.joinpatina.app/some/path/b.png');

      expect(image, isA<FileImage>());
      expect((image as FileImage).file.path, match.path);
    });

    test('a url with no basename match resolves deterministically to the same file', () {
      writeFile('a.png');
      writeFile('b.png');
      writeFile('c.png');

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      const url = 'https://media.joinpatina.app/no-match-key.jpg';

      final first = resolver.resolve(url) as FileImage;
      final second = resolver.resolve(url) as FileImage;

      expect(first.file.path, second.file.path);
    });

    test('different urls spread across at least two distinct files', () {
      writeFile('a.png');
      writeFile('b.png');
      writeFile('c.png');

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      final urls = List.generate(
        8,
        (i) => 'https://media.joinpatina.app/key-$i.jpg',
      );
      final resolvedPaths = urls
          .map((u) => (resolver.resolve(u) as FileImage).file.path)
          .toSet();

      expect(resolvedPaths.length, greaterThanOrEqualTo(2));
    });

    test('empty directory falls back to CachedNetworkImageProvider', () {
      final resolver = PlaceholderPostImageResolver(tempDir.path);
      const url = 'https://media.joinpatina.app/some-key.jpg';

      expect(resolver.resolve(url), equals(const CachedNetworkImageProvider(url)));
    });

    test('missing directory falls back to CachedNetworkImageProvider', () {
      final resolver = PlaceholderPostImageResolver('${tempDir.path}/does-not-exist');
      const url = 'https://media.joinpatina.app/some-key.jpg';

      expect(resolver.resolve(url), equals(const CachedNetworkImageProvider(url)));
    });

    test('non-image files in the directory are ignored', () {
      writeFile('notes.txt');
      final image = writeFile('only.png');

      final resolver = PlaceholderPostImageResolver(tempDir.path);
      final result = resolver.resolve('https://media.joinpatina.app/anything.jpg') as FileImage;

      expect(result.file.path, image.path);
    });
  });
}
