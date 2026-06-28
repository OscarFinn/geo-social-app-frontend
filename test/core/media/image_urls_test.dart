import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/image_urls.dart';

void main() {
  const master = 'https://media.joinpatina.app/posts/abc123.webp';

  group('postGridUrl', () {
    test('inserts cdn-cgi transform before the key', () {
      final url = postGridUrl(master);
      expect(
        url,
        'https://media.joinpatina.app/cdn-cgi/image/width=800,fit=scale-down,format=auto/posts/abc123.webp',
      );
    });
  });

  group('postThumbUrl', () {
    test('produces a square cover crop', () {
      final url = postThumbUrl(master);
      expect(
        url,
        'https://media.joinpatina.app/cdn-cgi/image/width=256,height=256,fit=cover,format=auto/posts/abc123.webp',
      );
    });
  });

  group('postFullUrl', () {
    test('scales down to max width without cropping', () {
      final url = postFullUrl(master);
      expect(
        url,
        'https://media.joinpatina.app/cdn-cgi/image/width=1200,fit=scale-down,format=auto/posts/abc123.webp',
      );
    });
  });

  group('edge cases', () {
    test('key with no path segments still builds correctly', () {
      const flat = 'https://media.joinpatina.app/flat.webp';
      expect(
        postThumbUrl(flat),
        'https://media.joinpatina.app/cdn-cgi/image/width=256,height=256,fit=cover,format=auto/flat.webp',
      );
    });

    test('returns null when imageUrl is null', () {
      expect(postGridUrl(null), isNull);
      expect(postThumbUrl(null), isNull);
      expect(postFullUrl(null), isNull);
    });
  });
}
