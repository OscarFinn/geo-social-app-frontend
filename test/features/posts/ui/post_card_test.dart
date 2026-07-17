import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/features/posts/comments_provider.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';
import 'package:geo_social/features/posts/ui/post_card.dart';

import '../../../support/fixtures.dart';

/// The smallest possible valid PNG: a 1x1 transparent pixel. Used to give
/// [MemoryImage] real bytes to decode without touching the network.
const kTransparentPixelBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];

class _FakeCommentsApi implements CommentsApi {
  @override
  Future<List<Comment>> getComments(String postId) async => [];
  @override
  Future<String> addComment(String postId, String body) async => '';
  @override
  Future<void> deleteComment(String commentId) async {}
}

final _post = buildPost(
  id: '1',
  userId: 'u1',
  username: 'alice',
  body: 'hello world',
  lat: 51.5074,
  lng: -0.1278,
);

PostStats _stats({String? userVote}) => PostStats(
      postId: '1',
      upvotes: 3,
      downvotes: 1,
      commentCount: 4,
      userVote: userVote,
    );

Future<void> _pump(
  WidgetTester tester,
  PostStats stats, {
  void Function(String userId)? onAuthorTap,
  ScrollController? scrollController,
  Post? post,
  ImageProvider Function(SignedMedia media, MediaVariant variant)? imageResolver,
}) async {
  final container = ProviderContainer(overrides: [
    commentsApiProvider.overrideWithValue(_FakeCommentsApi()),
    if (imageResolver != null)
      postImageResolverProvider.overrideWithValue(imageResolver),
  ]);
  container.read(postStatsProvider('1').notifier).seed(stats);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      home: Scaffold(
        body: PostCard(
          post: post ?? _post,
          onAuthorTap: onAuthorTap,
          scrollController: scrollController,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

Color? _iconColor(WidgetTester tester, Key key) {
  return tester
      .widget<Icon>(find.descendant(
        of: find.byKey(key),
        matching: find.byType(Icon),
      ))
      .color;
}

void main() {
  group('PostCard', () {
    testWidgets('tapping author header calls onAuthorTap with post userId', (tester) async {
      String? tappedId;
      await _pump(tester, _stats(), onAuthorTap: (id) => tappedId = id);
      await tester.tap(find.byKey(const Key('author-tap-area')));
      await tester.pump();
      expect(tappedId, 'u1');
    });

    testWidgets('author-tap-area absent when onAuthorTap is null', (tester) async {
      await _pump(tester, _stats());
      expect(find.byKey(const Key('author-tap-area')), findsNothing);
    });

    testWidgets('given no vote, neither button is highlighted', (tester) async {
      await _pump(tester, _stats());
      expect(_iconColor(tester, const Key('upvote-button')), isNull);
      expect(_iconColor(tester, const Key('downvote-button')), isNull);
    });

    testWidgets('given an upvote, upvote button is highlighted', (tester) async {
      await _pump(tester, _stats(userVote: 'up'));
      expect(_iconColor(tester, const Key('upvote-button')), isNotNull);
      expect(_iconColor(tester, const Key('downvote-button')), isNull);
    });

    testWidgets('given a downvote, downvote button is highlighted', (tester) async {
      await _pump(tester, _stats(userVote: 'down'));
      expect(_iconColor(tester, const Key('downvote-button')), isNotNull);
      expect(_iconColor(tester, const Key('upvote-button')), isNull);
    });

    testWidgets('a provided scrollController attaches to the card body',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await _pump(tester, _stats(), scrollController: controller);
      expect(controller.hasClients, isTrue);
    });

    testWidgets(
        'a post with a photo renders it through postImageResolverProvider, without touching the network',
        (tester) async {
      final photoPost = buildPost(
        id: '1',
        userId: 'u1',
        username: 'alice',
        body: 'hello world',
        lat: 51.5074,
        lng: -0.1278,
        image: media('posts/some-key.jpg'),
      );

      await _pump(
        tester,
        _stats(),
        post: photoPost,
        imageResolver: (_, _) => MemoryImage(
          Uint8List.fromList(kTransparentPixelBytes),
        ),
      );

      // skipOffstage: false — see the flush-layout test below for why.
      expect(find.byType(Image, skipOffstage: false), findsOneWidget);
    });

    testWidgets(
        'a photo post renders the image flush at the top, header directly under it',
        (tester) async {
      final photoPost = buildPost(
        id: '1',
        userId: 'u1',
        username: 'alice',
        body: 'hello world',
        lat: 51.5074,
        lng: -0.1278,
        image: media('posts/some-key.jpg'),
      );

      await _pump(
        tester,
        _stats(),
        post: photoPost,
        imageResolver: (_, _) => MemoryImage(
          Uint8List.fromList(kTransparentPixelBytes),
        ),
      );

      // skipOffstage: false — a still-decoding MemoryImage lays out at zero
      // height on the frames this harness pumps, and Flutter's SliverList
      // onstage bookkeeping excludes a zero-extent leading child from the
      // default finder. The ordering this test cares about doesn't depend on
      // the decoded pixel height.
      final imageDy =
          tester.getTopLeft(find.byType(Image, skipOffstage: false)).dy;
      final headerDy = tester.getTopLeft(find.text('alice')).dy;
      expect(imageDy, lessThanOrEqualTo(headerDy));
    });

    testWidgets(
        'a text-only post reserves 56px above the header so floating chrome '
        "never sits on it", (tester) async {
      await _pump(tester, _stats());

      final headerDy = tester.getTopLeft(find.text('alice')).dy;
      expect(headerDy, greaterThanOrEqualTo(56));
    });
  });
}
