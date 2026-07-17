import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/signed_media.dart';

void main() {
  group('SignedMedia.fromJson', () {
    test('parses key and token', () {
      final media = SignedMedia.fromJson({
        'key': 'posts/abc123.webp',
        'token': 'tok_xyz',
      });
      expect(media.key, 'posts/abc123.webp');
      expect(media.token, 'tok_xyz');
    });
  });

  group('equality', () {
    test('equal when key and token match', () {
      const a = SignedMedia(key: 'posts/1.webp', token: 'tok');
      const b = SignedMedia(key: 'posts/1.webp', token: 'tok');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('differs when key differs', () {
      const a = SignedMedia(key: 'posts/1.webp', token: 'tok');
      const b = SignedMedia(key: 'posts/2.webp', token: 'tok');
      expect(a == b, false);
    });

    test('differs when token differs', () {
      const a = SignedMedia(key: 'posts/1.webp', token: 'tok1');
      const b = SignedMedia(key: 'posts/1.webp', token: 'tok2');
      expect(a == b, false);
    });
  });
}
