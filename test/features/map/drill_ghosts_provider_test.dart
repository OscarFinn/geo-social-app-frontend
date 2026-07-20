import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/drill_ghosts_provider.dart';

NearPoint _point(String id) => NearPoint(
      id: id,
      lat: 51.5,
      lng: -0.1,
      score: 0,
      publishedAt: DateTime.utc(2026, 1, 1),
      visibility: Visibility.public,
      isFriend: false,
      isOwn: false,
      postType: PostType.textOnly,
    );

MarkerCluster _cluster(String id) => MarkerCluster(
      seed: _point(id),
      count: 1,
      radiusMetres: 100,
      spread: 0,
      memberIds: [id],
      hull: const [],
      centroid: const (lat: 51.5, lng: -0.1),
    );

ClusterEntry _entry(String seedId) => ClusterEntry(
      seedId: seedId,
      memberIds: [seedId],
      lat: 51.5,
      lng: -0.1,
      seedLat: 51.5,
      seedLng: -0.1,
    );

List<String> _ids(List<MarkerCluster> clusters) =>
    clusters.map((c) => c.seed.id).toList();

void main() {
  group('drillGhostsProvider', () {
    test('starts empty', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(drillGhostsProvider), isEmpty);
      expect(container.read(drillGhostTopLevelProvider), isEmpty);
    });

    group('pushLevel', () {
      test('captures the rendered clusters, excluding the tapped seed', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(drillGhostsProvider.notifier).pushLevel(
          [_cluster('a'), _cluster('b')],
          excludingSeedId: 'a',
        );

        expect(_ids(container.read(drillGhostTopLevelProvider)), ['b']);
      });

      test('a seed id absent from the rendered set changes nothing', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(drillGhostsProvider.notifier).pushLevel(
          [_cluster('a'), _cluster('b')],
          excludingSeedId: 'nope',
        );

        expect(_ids(container.read(drillGhostTopLevelProvider)), ['a', 'b']);
      });

      test('a second call stacks a new level; top level is the newest', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final notifier = container.read(drillGhostsProvider.notifier);

        notifier.pushLevel([_cluster('a')], excludingSeedId: 'nope');
        notifier.pushLevel([_cluster('b')], excludingSeedId: 'nope');

        expect(container.read(drillGhostsProvider), hasLength(2));
        expect(_ids(container.read(drillGhostTopLevelProvider)), ['b']);
      });
    });

    group('reactive shrink (driven by panelStackProvider)', () {
      test('growing the ClusterEntry count without a pushLevel call is a no-op', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        // Force build (and its panelStackProvider listener) before the push.
        container.read(drillGhostsProvider);

        container.read(panelStackProvider.notifier).push(_entry('s1'));

        expect(container.read(drillGhostsProvider), isEmpty);
      });

      test('popping the ClusterEntry that owns the top level truncates it away', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final stack = container.read(panelStackProvider.notifier);
        final ghosts = container.read(drillGhostsProvider.notifier);

        stack.push(_entry('s1'));
        ghosts.pushLevel([_cluster('a')], excludingSeedId: 'nope');

        stack.pop();

        expect(container.read(drillGhostsProvider), isEmpty);
        expect(container.read(drillGhostTopLevelProvider), isEmpty);
      });

      test(
        'two nested drills: popping the inner ClusterEntry reveals the parent level',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          final stack = container.read(panelStackProvider.notifier);
          final ghosts = container.read(drillGhostsProvider.notifier);

          stack.push(_entry('s1'));
          ghosts.pushLevel([_cluster('a')], excludingSeedId: 'nope');
          stack.push(_entry('s2'));
          ghosts.pushLevel([_cluster('b')], excludingSeedId: 'nope');

          stack.pop(); // back to s1

          expect(_ids(container.read(drillGhostTopLevelProvider)), ['a']);
        },
      );

      test(
        'a PostDetailEntry pushed over a drill does not shrink the ghost stack',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          final stack = container.read(panelStackProvider.notifier);
          final ghosts = container.read(drillGhostsProvider.notifier);

          stack.push(_entry('s1'));
          ghosts.pushLevel([_cluster('a')], excludingSeedId: 'nope');
          stack.push(
            const PostDetailEntry(hasPhoto: false, 
              postId: 'p1',
              siblingIds: ['p1'],
              lat: 51.5,
              lng: -0.1,
            ),
          );

          expect(_ids(container.read(drillGhostTopLevelProvider)), ['a']);
        },
      );

      test('collapsing the whole stack clears every ghost level', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final stack = container.read(panelStackProvider.notifier);
        final ghosts = container.read(drillGhostsProvider.notifier);

        stack.push(_entry('s1'));
        ghosts.pushLevel([_cluster('a')], excludingSeedId: 'nope');
        stack.push(_entry('s2'));
        ghosts.pushLevel([_cluster('b')], excludingSeedId: 'nope');

        stack.collapse();

        expect(container.read(drillGhostsProvider), isEmpty);
      });

      test(
        'replacing the top ClusterEntry at equal count is a no-op this job',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          final stack = container.read(panelStackProvider.notifier);
          final ghosts = container.read(drillGhostsProvider.notifier);

          stack.push(_entry('s1'));
          ghosts.pushLevel([_cluster('a')], excludingSeedId: 'nope');

          stack.replaceTop(_entry('s2'));

          expect(_ids(container.read(drillGhostTopLevelProvider)), ['a']);
        },
      );
    });

    group('retarget', () {
      test("swaps the top level's excluded seed, clusters unchanged", () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final notifier = container.read(drillGhostsProvider.notifier);

        notifier.pushLevel([_cluster('a'), _cluster('b')], excludingSeedId: 'a');
        notifier.retarget('b');

        expect(_ids(container.read(drillGhostTopLevelProvider)), ['a']);
      });

      test('is a no-op on an empty ghost stack', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(drillGhostsProvider.notifier).retarget('x');

        expect(container.read(drillGhostsProvider), isEmpty);
      });

      test('only retargets the top level; a deeper level is untouched', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final stack = container.read(panelStackProvider.notifier);
        final ghosts = container.read(drillGhostsProvider.notifier);

        stack.push(_entry('s1'));
        ghosts.pushLevel([_cluster('a'), _cluster('x')], excludingSeedId: 's1');
        stack.push(_entry('s2'));
        ghosts.pushLevel([_cluster('b'), _cluster('y')], excludingSeedId: 's2');

        ghosts.retarget('y');

        expect(_ids(container.read(drillGhostTopLevelProvider)), ['b']);
        stack.pop(); // reveal the s1 level
        expect(_ids(container.read(drillGhostTopLevelProvider)), ['a', 'x']);
      });
    });

    group(
      'drill-root transfer coherence (docs/ux-guidelines.md §4, §8 open question 3)',
      () {
        test(
          'replaceDrillRoot + retarget together: detail popped, level count '
          'unchanged, top level retargeted',
          () {
            final container = ProviderContainer();
            addTearDown(container.dispose);
            final stack = container.read(panelStackProvider.notifier);
            final ghosts = container.read(drillGhostsProvider.notifier);
            container.read(drillGhostsProvider); // force build before pushes

            stack.push(_entry('s1'));
            ghosts.pushLevel(
              [_cluster('s1'), _cluster('a'), _cluster('b')],
              excludingSeedId: 's1',
            );
            stack.push(
              const PostDetailEntry(hasPhoto: false, 
                postId: 'p1',
                siblingIds: ['p1'],
                lat: 51.5,
                lng: -0.1,
              ),
            );

            ghosts.retarget('a');
            stack.replaceDrillRoot(_entry('a'));

            expect(container.read(panelStackProvider), [_entry('a')]);
            expect(container.read(drillGhostsProvider), hasLength(1));
            expect(_ids(container.read(drillGhostTopLevelProvider)), ['s1', 'b']);
          },
        );
      },
    );
  });
}
