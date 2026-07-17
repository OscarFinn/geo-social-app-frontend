import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';

Map<String, dynamic> _baseJson() => {
      'id': 'p1',
      'user_id': 'u1',
      'username': 'alice',
      'body': 'hello',
      'lat': 51.5,
      'lng': -0.1,
      'post_type': 'text_only',
      'visibility': 'public',
      'upvotes': 0,
      'downvotes': 0,
      'pinned_at': '2026-05-01T12:00:00Z',
      'comment_count': 0,
      'is_friend': false,
    };

void main() {
  group('Post.fromJson', () {
    test('image and avatar are null when absent from the payload', () {
      final post = Post.fromJson(_baseJson());
      expect(post.image, isNull);
      expect(post.avatar, isNull);
    });

    test('image and avatar are null when explicitly null', () {
      final post = Post.fromJson({
        ..._baseJson(),
        'image': null,
        'avatar': null,
      });
      expect(post.image, isNull);
      expect(post.avatar, isNull);
    });

    test('parses image as SignedMedia', () {
      final post = Post.fromJson({
        ..._baseJson(),
        'image': {'key': 'posts/abc.webp', 'token': 'tok_img'},
      });
      expect(post.image?.key, 'posts/abc.webp');
      expect(post.image?.token, 'tok_img');
    });

    test('parses avatar as SignedMedia', () {
      final post = Post.fromJson({
        ..._baseJson(),
        'avatar': {'key': 'avatars/xyz.webp', 'token': 'tok_avatar'},
      });
      expect(post.avatar?.key, 'avatars/xyz.webp');
      expect(post.avatar?.token, 'tok_avatar');
    });

    test('image and avatar can both be present', () {
      final post = Post.fromJson({
        ..._baseJson(),
        'image': {'key': 'posts/abc.webp', 'token': 'tok_img'},
        'avatar': {'key': 'avatars/xyz.webp', 'token': 'tok_avatar'},
      });
      expect(post.image?.key, 'posts/abc.webp');
      expect(post.avatar?.key, 'avatars/xyz.webp');
    });
  });

  group('copyWith', () {
    test('preserves image and avatar untouched', () {
      final post = Post.fromJson({
        ..._baseJson(),
        'image': {'key': 'posts/abc.webp', 'token': 'tok_img'},
        'avatar': {'key': 'avatars/xyz.webp', 'token': 'tok_avatar'},
      });
      final copy = post.copyWith(body: 'new body');
      expect(copy.image, post.image);
      expect(copy.avatar, post.avatar);
      expect(copy.body, 'new body');
    });
  });
}
