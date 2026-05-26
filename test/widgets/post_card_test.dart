import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/models/post.dart';
import 'package:geo_social/models/post_stats.dart';
import 'package:geo_social/widgets/posts/post_card.dart';

final _post = Post(
  id: '1',
  userId: 'u1',
  username: 'alice',
  body: 'hello world',
  lat: 51.5074,
  lng: -0.1278,
  createdAt: DateTime(2026, 5, 23, 12, 0),
  mediaUrls: const [],
);

PostStats _stats({String? userVote}) => PostStats(
      postId: '1',
      upvotes: 3,
      downvotes: 1,
      commentCount: 4,
      userVote: userVote,
    );

Widget _wrap(Widget child) =>
    ProviderScope(child: MaterialApp(home: Scaffold(body: child)));

Color? _iconColor(WidgetTester tester, Key key) {
  return tester
      .widget<Icon>(find.descendant(
        of: find.byKey(key),
        matching: find.byType(Icon),
      ))
      .color;
}

void main() {
  group('PostCard voting', () {
    group('given no vote has been cast', () {
      testWidgets('when rendered, then neither vote button is highlighted',
          (tester) async {
        await tester.pumpWidget(_wrap(PostCard(post: _post, stats: _stats())));
        expect(_iconColor(tester, const Key('upvote-button')), isNull);
        expect(_iconColor(tester, const Key('downvote-button')), isNull);
      });

      testWidgets('when upvote is tapped, then upvote button is highlighted',
          (tester) async {
        await tester.pumpWidget(_wrap(PostCard(post: _post, stats: _stats())));
        await tester.tap(find.byKey(const Key('upvote-button')));
        await tester.pump();
        expect(_iconColor(tester, const Key('upvote-button')), isNotNull);
      });

      testWidgets('when downvote is tapped, then downvote button is highlighted',
          (tester) async {
        await tester.pumpWidget(_wrap(PostCard(post: _post, stats: _stats())));
        await tester.tap(find.byKey(const Key('downvote-button')));
        await tester.pump();
        expect(_iconColor(tester, const Key('downvote-button')), isNotNull);
      });
    });

    group('given an upvote has been cast', () {
      testWidgets('when rendered, then upvote button is highlighted',
          (tester) async {
        await tester.pumpWidget(
            _wrap(PostCard(post: _post, stats: _stats(userVote: 'up'))));
        expect(_iconColor(tester, const Key('upvote-button')), isNotNull);
        expect(_iconColor(tester, const Key('downvote-button')), isNull);
      });

      testWidgets('when upvote is tapped again, then vote is deselected',
          (tester) async {
        await tester.pumpWidget(
            _wrap(PostCard(post: _post, stats: _stats(userVote: 'up'))));
        await tester.tap(find.byKey(const Key('upvote-button')));
        await tester.pump();
        expect(_iconColor(tester, const Key('upvote-button')), isNull);
      });

      testWidgets(
          'when downvote is tapped, then downvote is highlighted and upvote is not',
          (tester) async {
        await tester.pumpWidget(
            _wrap(PostCard(post: _post, stats: _stats(userVote: 'up'))));
        await tester.tap(find.byKey(const Key('downvote-button')));
        await tester.pump();
        expect(_iconColor(tester, const Key('upvote-button')), isNull);
        expect(_iconColor(tester, const Key('downvote-button')), isNotNull);
      });
    });

    group('given a downvote has been cast', () {
      testWidgets('when rendered, then downvote button is highlighted',
          (tester) async {
        await tester.pumpWidget(
            _wrap(PostCard(post: _post, stats: _stats(userVote: 'down'))));
        expect(_iconColor(tester, const Key('downvote-button')), isNotNull);
        expect(_iconColor(tester, const Key('upvote-button')), isNull);
      });

      testWidgets('when downvote is tapped again, then vote is deselected',
          (tester) async {
        await tester.pumpWidget(
            _wrap(PostCard(post: _post, stats: _stats(userVote: 'down'))));
        await tester.tap(find.byKey(const Key('downvote-button')));
        await tester.pump();
        expect(_iconColor(tester, const Key('downvote-button')), isNull);
      });

      testWidgets(
          'when upvote is tapped, then upvote is highlighted and downvote is not',
          (tester) async {
        await tester.pumpWidget(
            _wrap(PostCard(post: _post, stats: _stats(userVote: 'down'))));
        await tester.tap(find.byKey(const Key('upvote-button')));
        await tester.pump();
        expect(_iconColor(tester, const Key('downvote-button')), isNull);
        expect(_iconColor(tester, const Key('upvote-button')), isNotNull);
      });
    });
  });
}
