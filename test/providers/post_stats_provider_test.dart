import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/models/post_stats.dart';
import 'package:geo_social/providers/post_stats_provider.dart';

PostStats _stats({String? userVote}) => PostStats(
      postId: 'post1',
      upvotes: 10,
      downvotes: 3,
      commentCount: 5,
      userVote: userVote,
    );

ProviderContainer _container() => ProviderContainer();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('postStatsProvider', () {
    group('given an unseeded provider', () {
      test('when accessed, then state is null', () {
        final container = _container();
        addTearDown(container.dispose);

        expect(container.read(postStatsProvider('post1')), isNull);
      });
    });

    group('given seeded stats with no existing vote', () {
      test('when upvoted, then optimisticVote is 1 and userVote is up', () async {
        final container = _container();
        addTearDown(container.dispose);

        container.read(postStatsProvider('post1').notifier).seed(_stats());
        final future = container.read(postStatsProvider('post1').notifier).vote('up');

        final state = container.read(postStatsProvider('post1'));
        expect(state?.optimisticVote, 1);
        expect(state?.userVote, 'up');

        await future;
      });

      test('when downvoted, then optimisticVote is -1 and userVote is down', () async {
        final container = _container();
        addTearDown(container.dispose);

        container.read(postStatsProvider('post1').notifier).seed(_stats());
        final future = container.read(postStatsProvider('post1').notifier).vote('down');

        final state = container.read(postStatsProvider('post1'));
        expect(state?.optimisticVote, -1);
        expect(state?.userVote, 'down');

        await future;
      });
    });

    group('given seeded stats with an existing up vote', () {
      test('when upvoted again, then vote is removed and optimisticVote is -1', () async {
        final container = _container();
        addTearDown(container.dispose);

        container.read(postStatsProvider('post1').notifier).seed(_stats(userVote: 'up'));
        final future = container.read(postStatsProvider('post1').notifier).vote('up');

        final state = container.read(postStatsProvider('post1'));
        expect(state?.optimisticVote, -1);
        expect(state?.userVote, isNull);

        await future;
      });

      test('when downvoted, then vote switches and optimisticVote is -2', () async {
        final container = _container();
        addTearDown(container.dispose);

        container.read(postStatsProvider('post1').notifier).seed(_stats(userVote: 'up'));
        final future = container.read(postStatsProvider('post1').notifier).vote('down');

        final state = container.read(postStatsProvider('post1'));
        expect(state?.optimisticVote, -2);
        expect(state?.userVote, 'down');

        await future;
      });
    });

    group('given seeded stats with an existing down vote', () {
      test('when downvoted again, then vote is removed and optimisticVote is 1', () async {
        final container = _container();
        addTearDown(container.dispose);

        container.read(postStatsProvider('post1').notifier).seed(_stats(userVote: 'down'));
        final future = container.read(postStatsProvider('post1').notifier).vote('down');

        final state = container.read(postStatsProvider('post1'));
        expect(state?.optimisticVote, 1);
        expect(state?.userVote, isNull);

        await future;
      });

      test('when upvoted, then vote switches and optimisticVote is 2', () async {
        final container = _container();
        addTearDown(container.dispose);

        container.read(postStatsProvider('post1').notifier).seed(_stats(userVote: 'down'));
        final future = container.read(postStatsProvider('post1').notifier).vote('up');

        final state = container.read(postStatsProvider('post1'));
        expect(state?.optimisticVote, 2);
        expect(state?.userVote, 'up');

        await future;
      });
    });

    group('given seeded stats when the API call fails', () {
      test('when voted, then state reverts to before the vote', () async {
        final container = _container();
        addTearDown(container.dispose);

        container.read(postStatsProvider('post1').notifier).seed(_stats());
        await container.read(postStatsProvider('post1').notifier).vote('up');

        final state = container.read(postStatsProvider('post1'));
        expect(state?.optimisticVote, 0);
        expect(state?.userVote, isNull);
      });
    });
  });
}
