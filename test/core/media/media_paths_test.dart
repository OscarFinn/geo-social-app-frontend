import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/media_paths.dart';

void main() {
  const key = 'posts/abc123.webp';

  group('mediaVariantPath', () {
    test('postThumb', () {
      expect(
        mediaVariantPath(key, MediaVariant.postThumb),
        'cdn-cgi/image/width=256,height=256,fit=cover,format=auto/posts/abc123.webp',
      );
    });

    test('postGrid', () {
      expect(
        mediaVariantPath(key, MediaVariant.postGrid),
        'cdn-cgi/image/width=1024,height=1024,fit=scale-down,format=auto/posts/abc123.webp',
      );
    });

    test('postFull is the master key with no transform', () {
      expect(mediaVariantPath(key, MediaVariant.postFull), 'posts/abc123.webp');
    });

    test('avatarThumb', () {
      expect(
        mediaVariantPath('avatars/xyz.webp', MediaVariant.avatarThumb),
        'cdn-cgi/image/width=128,height=128,fit=cover,format=auto/avatars/xyz.webp',
      );
    });

    test('avatarFull', () {
      expect(
        mediaVariantPath('avatars/xyz.webp', MediaVariant.avatarFull),
        'cdn-cgi/image/width=512,height=512,fit=cover,format=auto/avatars/xyz.webp',
      );
    });
  });

  group('mediaVariantUrl', () {
    test('prefixes the production origin onto the variant path', () {
      expect(
        mediaVariantUrl(key, MediaVariant.postThumb),
        'https://media.joinpatina.app/cdn-cgi/image/width=256,height=256,fit=cover,format=auto/posts/abc123.webp',
      );
    });

    test('postFull is origin + bare key', () {
      expect(
        mediaVariantUrl(key, MediaVariant.postFull),
        'https://media.joinpatina.app/posts/abc123.webp',
      );
    });
  });
}
