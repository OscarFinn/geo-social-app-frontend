import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/features/posts/comments_provider.dart';

class FakeCommentsApi implements CommentsApi {
  FakeCommentsApi({
    this.comments = const [],
    this.addResult = 'new-comment-id',
    this.shouldFailAdd = false,
    this.shouldFailDelete = false,
  });

  final List<Comment> comments;
  final String addResult;
  final bool shouldFailAdd;
  final bool shouldFailDelete;

  @override
  Future<List<Comment>> getComments(String postId) async => comments;

  @override
  Future<String> addComment(String postId, String body) async {
    if (shouldFailAdd) throw Exception('failed');
    return addResult;
  }

  @override
  Future<void> deleteComment(String commentId) async {
    if (shouldFailDelete) throw Exception('failed');
  }
}

Comment _comment(String id) => Comment(
  id: id,
  postId: 'post1',
  userId: 'u1',
  username: 'alice',
  body: 'comment $id',
  createdAt: DateTime(2026, 5, 26, 12),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('commentsProvider', () {
    group('given a post with existing comments', () {
      test(
        'when built, then state contains the comments oldest first',
        () async {
          final comments = [_comment('1'), _comment('2')];

          final container = ProviderContainer(
            overrides: [
              commentsApiProvider.overrideWithValue(
                FakeCommentsApi(comments: comments),
              ),
            ],
          );
          addTearDown(container.dispose);

          await container.read(commentsProvider('post1').future);

          final state = container.read(commentsProvider('post1')).value!;
          expect(state.map((c) => c.id), ['1', '2']);
        },
      );
    });

    group('given a successful comment add', () {
      test(
        'when addComment is called, then the comment appears at the top immediately',
        () async {
          final comments = [_comment('1')];

          final container = ProviderContainer(
            overrides: [
              commentsApiProvider.overrideWithValue(
                FakeCommentsApi(comments: comments),
              ),
            ],
          );
          addTearDown(container.dispose);

          await container.read(commentsProvider('post1').future);
          final future = container
              .read(commentsProvider('post1').notifier)
              .addComment('hello');

          final state = container.read(commentsProvider('post1')).value!;
          expect(state.first.body, 'hello');
          expect(state.length, 2);

          await future;
        },
      );
    });

    group('given a failed comment add', () {
      test(
        'when addComment fails, then the optimistic comment is removed',
        () async {
          final comments = [_comment('1')];

          final container = ProviderContainer(
            overrides: [
              commentsApiProvider.overrideWithValue(
                FakeCommentsApi(comments: comments, shouldFailAdd: true),
              ),
            ],
          );
          addTearDown(container.dispose);

          await container.read(commentsProvider('post1').future);
          await container
              .read(commentsProvider('post1').notifier)
              .addComment('hello');

          final state = container.read(commentsProvider('post1')).value!;
          expect(state.length, 1);
          expect(state.first.id, '1');
        },
      );
    });

    group('given a successful comment delete', () {
      test(
        'when deleteComment is called, then the comment is removed immediately',
        () async {
          final comments = [_comment('1'), _comment('2')];

          final container = ProviderContainer(
            overrides: [
              commentsApiProvider.overrideWithValue(
                FakeCommentsApi(comments: comments),
              ),
            ],
          );
          addTearDown(container.dispose);

          await container.read(commentsProvider('post1').future);
          final future = container
              .read(commentsProvider('post1').notifier)
              .deleteComment('1');

          final state = container.read(commentsProvider('post1')).value!;
          expect(state.map((c) => c.id), ['2']);

          await future;
        },
      );
    });

    group('given a failed comment delete', () {
      test('when deleteComment fails, then the comment is restored', () async {
        final comments = [_comment('1'), _comment('2')];

        final container = ProviderContainer(
          overrides: [
            commentsApiProvider.overrideWithValue(
              FakeCommentsApi(comments: comments, shouldFailDelete: true),
            ),
          ],
        );
        addTearDown(container.dispose);

        await container.read(commentsProvider('post1').future);
        await container
            .read(commentsProvider('post1').notifier)
            .deleteComment('1');

        final state = container.read(commentsProvider('post1')).value!;
        expect(state.map((c) => c.id), ['1', '2']);
      });
    });
  });
}
