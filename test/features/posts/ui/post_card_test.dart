import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/features/posts/comments_provider.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';
import 'package:geo_social/features/posts/ui/post_card.dart';

import '../../../support/fixtures.dart';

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
}) async {
  final container = ProviderContainer(overrides: [
    commentsApiProvider.overrideWithValue(_FakeCommentsApi()),
  ]);
  container.read(postStatsProvider('1').notifier).seed(stats);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      home: Scaffold(
        body: PostCard(
          post: _post,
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
  });
}
