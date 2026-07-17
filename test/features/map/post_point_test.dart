import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post_point.dart';
import 'package:geo_social/core/models/signed_media.dart';

Map<String, dynamic> _baseJson() => {
      'id': 'abc-123',
      'lat': 51.5,
      'lng': -0.1,
      'cell': '891f1d48177ffff',
      'score': 7,
      'published_at': '2026-05-01T12:00:00Z',
      'visibility': 'public',
      'is_friend': true,
      'is_own': false,
      'post_type': 'camera',
    };

void main() {
  group('PostPoint.fromJson', () {
    test('throws on an unrecognised post_type', () {
      expect(
        () => PostPoint.fromJson({..._baseJson(), 'post_type': 'video'}),
        throwsArgumentError,
      );
    });

    test('throws on an unrecognised visibility', () {
      expect(
        () => PostPoint.fromJson({..._baseJson(), 'visibility': 'secret'}),
        throwsArgumentError,
      );
    });

    test('image is null when absent', () {
      final point = PostPoint.fromJson(_baseJson());
      expect(point.image, isNull);
    });

    test('parses image as SignedMedia when present', () {
      final point = PostPoint.fromJson({
        ..._baseJson(),
        'image': {'key': 'posts/abc.webp', 'token': 'tok'},
      });
      expect(point.image, const SignedMedia(key: 'posts/abc.webp', token: 'tok'));
    });
  });
}
