import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/media_paths.dart';

void main() {
  const key = 'posts/abc123.webp';

  group('mediaVariantPath', () {
    for (final entry in mediaVariantWireNames.entries) {
      test('${entry.key.name} routes through v/${entry.value}/', () {
        expect(mediaVariantPath(key, entry.key), 'v/${entry.value}/$key');
      });
    }

    test('postFull is the master key with no transform', () {
      expect(mediaVariantPath(key, MediaVariant.postFull), key);
    });
  });

  group('mediaVariantUrl', () {
    test('prefixes the production origin onto the variant path', () {
      const variant = MediaVariant.postThumb;
      expect(
        mediaVariantUrl(key, variant),
        'https://media.joinpatina.app/v/${mediaVariantWireNames[variant]}/$key',
      );
    });

    test('postFull is origin + bare key', () {
      expect(
        mediaVariantUrl(key, MediaVariant.postFull),
        'https://media.joinpatina.app/$key',
      );
    });
  });
}
