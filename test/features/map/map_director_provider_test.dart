import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/features/map/map_director_provider.dart';
import 'package:geo_social/features/map/map_focus_provider.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';

import '../../support/fixtures.dart';

void main() {
  group('mapDirectorProvider', () {
    group('lock + content (from createPost active + stack)', () {
      test('browse → unlocked, content visible, no focal', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final director = container.read(mapDirectorProvider);

        expect(director.locked, isFalse);
        expect(director.contentOpacity, 1.0);
        expect(director.focalLat, isNull);
        expect(director.returnOnClose, isFalse);
        expect(director.composing, isFalse);
      });

      test('pin placement → locked, content hidden, returns on close', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(composeProvider.notifier).beginCreate();

        final director = container.read(mapDirectorProvider);

        expect(director.locked, isTrue);
        expect(director.contentOpacity, kPlacementContentOpacity);
        expect(director.returnOnClose, isTrue);
      });

      test('panel open → locked, but map content still visible', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(panelStackProvider.notifier).push(const ProfileEntry());

        final director = container.read(mapDirectorProvider);

        expect(director.locked, isTrue);
        expect(director.contentOpacity, 1.0);
        expect(director.returnOnClose, isFalse);
        expect(director.composing, isFalse);
      });
    });

    group('locked (derived from PanelUxPolicy)', () {
      test('free-mode top entry: locked only outside panLiveDetents', () {
        final container = ProviderContainer(
          overrides: [
            panelUxPolicyProvider.overrideWithValue(
              const PanelUxPolicy(panLiveDetents: {PanelDetent.medium}),
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(panelStackProvider.notifier).push(const FriendsEntry());

        container.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
        expect(container.read(mapDirectorProvider).locked, isFalse);

        container.read(panelDetentProvider.notifier).settle(PanelDetent.large);
        expect(container.read(mapDirectorProvider).locked, isTrue);
      });

      test(
        'scene top entry: locked at every detent regardless of panLiveDetents',
        () {
          final container = ProviderContainer(
            overrides: [
              panelUxPolicyProvider.overrideWithValue(
                const PanelUxPolicy(
                  panLiveDetents: {PanelDetent.medium, PanelDetent.large},
                ),
              ),
            ],
          );
          addTearDown(container.dispose);

          container
              .read(panelStackProvider.notifier)
              .push(
                const ClusterEntry(
                  leaderId: 's1',
                  memberIds: ['p1'],
                  lat: 51.5,
                  lng: -0.1,
                  leaderLat: 51.5,
                  leaderLng: -0.1,
                ),
              );

          container
              .read(panelDetentProvider.notifier)
              .settle(PanelDetent.medium);
          expect(container.read(mapDirectorProvider).locked, isTrue);

          container
              .read(panelDetentProvider.notifier)
              .settle(PanelDetent.large);
          expect(container.read(mapDirectorProvider).locked, isTrue);
        },
      );

      test(
        'no panel: unlocked when createPost inactive, locked when active',
        () {
          final container = ProviderContainer(
            overrides: [
              panelUxPolicyProvider.overrideWithValue(
                const PanelUxPolicy(panLiveDetents: {PanelDetent.medium}),
              ),
            ],
          );
          addTearDown(container.dispose);

          expect(container.read(mapDirectorProvider).locked, isFalse);

          container.read(composeProvider.notifier).beginCreate();
          expect(container.read(mapDirectorProvider).locked, isTrue);
        },
      );
    });

    group('focal (from the active panel via mapFocus)', () {
      test(
        'centreOnPost surfaces as the camera target + primary highlight',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);

          container
              .read(mapFocusProvider.notifier)
              .centreOnPost(buildPost(id: 'p1', lat: 51.6, lng: -0.2));

          final director = container.read(mapDirectorProvider);

          expect(director.focalLat, 51.6);
          expect(director.focalLng, -0.2);
          expect(director.primaryId, 'p1');
        },
      );

      test(
        'centreOnPosition with extentMetres surfaces as focalExtentMetres',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);

          container
              .read(mapFocusProvider.notifier)
              .centreOnPosition(51.6, -0.2, extentMetres: 80);

          final director = container.read(mapDirectorProvider);

          expect(director.focalLat, 51.6);
          expect(director.focalLng, -0.2);
          expect(director.focalExtentMetres, 80);
        },
      );

      test(
        'centreOnPost never carries an extent (post detail stays zoom-preserved)',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);

          container
              .read(mapFocusProvider.notifier)
              .centreOnPost(buildPost(id: 'p1', lat: 51.6, lng: -0.2));

          expect(container.read(mapDirectorProvider).focalExtentMetres, isNull);
        },
      );

      test('setHighlight surfaces as the highlight set', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(mapFocusProvider.notifier).setHighlight({'p1', 'p2'});

        final director = container.read(mapDirectorProvider);

        expect(director.highlightIds, {'p1', 'p2'});
      });

      test('active (placing) suppresses any stale focus', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        container
            .read(mapFocusProvider.notifier)
            .centreOnPost(buildPost(id: 'p1', lat: 51.6, lng: -0.2));

        container.read(composeProvider.notifier).beginCreate();

        final director = container.read(mapDirectorProvider);

        expect(director.focalLat, isNull);
        expect(director.primaryId, isNull);
        expect(director.highlightIds, isEmpty);
      });

      test('active composing (panel open) uses committed pin as focal', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(composeProvider.notifier).beginCreate();
        container.read(composeProvider.notifier).commitPin(51.5, -0.1);
        container
            .read(panelStackProvider.notifier)
            .push(const CreatePostEntry());

        final director = container.read(mapDirectorProvider);

        expect(director.focalLat, 51.5);
        expect(director.focalLng, -0.1);
        expect(director.composing, isTrue);
      });

      test(
        'composing never carries an extent, even over a stale drill extent',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);

          container
              .read(mapFocusProvider.notifier)
              .centreOnPosition(51.6, -0.2, extentMetres: 80);

          container.read(composeProvider.notifier).beginCreate();
          container.read(composeProvider.notifier).commitPin(51.5, -0.1);
          container
              .read(panelStackProvider.notifier)
              .push(const CreatePostEntry());

          expect(container.read(mapDirectorProvider).focalExtentMetres, isNull);
        },
      );

      test('composing is true only while active with a panel open, not '
          'during placement', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(composeProvider.notifier).beginCreate();
        container.read(composeProvider.notifier).commitPin(51.5, -0.1);

        // Placing: panel stack empty.
        expect(container.read(mapDirectorProvider).composing, isFalse);

        // Composing: panel open.
        container
            .read(panelStackProvider.notifier)
            .push(const CreatePostEntry());
        expect(container.read(mapDirectorProvider).composing, isTrue);
      });
    });

    group('tapPolicy', () {
      test('default is the no-op policy', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        expect(
          container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
          EmptyMapTap.none,
        );
      });

      test('fresh-create compose → bare-map tap adjusts the pin', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final pin = container.read(composeProvider.notifier);
        pin.beginCreate();
        pin.commitPin(51.5, -0.1);
        container
            .read(panelStackProvider.notifier)
            .push(const CreatePostEntry());

        expect(
          container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
          EmptyMapTap.adjustPin,
        );
      });

      test('edit-draft compose → no map-tap adjust (location locked)', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final draft = buildPost(id: 'd1', lat: 51.7, lng: -0.3);
        container.read(composeProvider.notifier).beginEdit(draft);
        container
            .read(panelStackProvider.notifier)
            .push(CreatePostEntry(draft: draft));

        expect(
          container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
          EmptyMapTap.none,
        );
      });

      test('placement (no panel) → no map-tap adjust', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(composeProvider.notifier).beginCreate();

        expect(
          container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
          EmptyMapTap.none,
        );
      });

      test(
        'free top at a detent whose gestures are not live → yieldDetent',
        () {
          final container = ProviderContainer(
            overrides: [
              panelUxPolicyProvider.overrideWithValue(
                const PanelUxPolicy(
                  panLiveDetents: {PanelDetent.medium},
                  mapTapYieldTarget: PanelDetent.medium,
                ),
              ),
            ],
          );
          addTearDown(container.dispose);

          container
              .read(panelStackProvider.notifier)
              .push(const FriendsEntry());
          container
              .read(panelDetentProvider.notifier)
              .settle(PanelDetent.large);

          expect(
            container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
            EmptyMapTap.yieldDetent,
          );
        },
      );

      test('free top at a detent whose gestures are live → default no-op', () {
        final container = ProviderContainer(
          overrides: [
            panelUxPolicyProvider.overrideWithValue(
              const PanelUxPolicy(
                panLiveDetents: {PanelDetent.medium},
                mapTapYieldTarget: PanelDetent.medium,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(panelStackProvider.notifier).push(const FriendsEntry());
        container.read(panelDetentProvider.notifier).settle(PanelDetent.medium);

        expect(
          container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
          EmptyMapTap.none,
        );
      });

      test(
        'fresh-create compose keeps adjustPin even where a yield would apply',
        () {
          final container = ProviderContainer(
            overrides: [
              panelUxPolicyProvider.overrideWithValue(
                const PanelUxPolicy(
                  panLiveDetents: {PanelDetent.medium},
                  mapTapYieldTarget: PanelDetent.medium,
                ),
              ),
            ],
          );
          addTearDown(container.dispose);

          final pin = container.read(composeProvider.notifier);
          pin.beginCreate();
          pin.commitPin(51.5, -0.1);
          container
              .read(panelStackProvider.notifier)
              .push(const CreatePostEntry());
          container
              .read(panelDetentProvider.notifier)
              .settle(PanelDetent.large);

          expect(
            container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
            EmptyMapTap.adjustPin,
          );
        },
      );
    });

    group('tapPolicy: cluster drill on top', () {
      ClusterEntry clusterEntry(String leaderId) => ClusterEntry(
        leaderId: leaderId,
        memberIds: const ['p1'],
        lat: 51.5,
        lng: -0.1,
        leaderLat: 51.5,
        leaderLng: -0.1,
      );

      test('a ClusterEntry on top → drillOut regardless of detent', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(panelStackProvider.notifier).push(clusterEntry('s1'));

        container.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
        expect(
          container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
          EmptyMapTap.drillOut,
        );

        container.read(panelDetentProvider.notifier).settle(PanelDetent.large);
        expect(
          container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
          EmptyMapTap.drillOut,
        );
      });

      test(
        'a post detail pushed over a drill keeps the anchored yield behaviour, not drillOut',
        () {
          final container = ProviderContainer(
            overrides: [
              panelUxPolicyProvider.overrideWithValue(
                const PanelUxPolicy(
                  panLiveDetents: {PanelDetent.medium},
                  mapTapYieldTarget: PanelDetent.medium,
                ),
              ),
            ],
          );
          addTearDown(container.dispose);

          container.read(panelStackProvider.notifier)
            ..push(clusterEntry('s1'))
            ..push(
              const PostDetailEntry(
                hasPhoto: false,
                postId: 'p1',
                siblingIds: ['p1'],
                lat: 51.5,
                lng: -0.1,
              ),
            );

          container
              .read(panelDetentProvider.notifier)
              .settle(PanelDetent.large);
          expect(
            container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
            EmptyMapTap.yieldDetent,
          );

          container
              .read(panelDetentProvider.notifier)
              .settle(PanelDetent.medium);
          expect(
            container.read(mapDirectorProvider).tapPolicy.onEmptyMap,
            EmptyMapTap.none,
          );
        },
      );
    });

    group('drillScope', () {
      ClusterEntry clusterEntry(String leaderId) => ClusterEntry(
        leaderId: leaderId,
        memberIds: const ['p1'],
        lat: 51.5,
        lng: -0.1,
        leaderLat: 51.5,
        leaderLng: -0.1,
      );

      test('null when no panel is open', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        expect(container.read(mapDirectorProvider).drillScope, isNull);
      });

      test('null for a stack with no ClusterEntry', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(panelStackProvider.notifier).push(const ProfileEntry());

        expect(container.read(mapDirectorProvider).drillScope, isNull);
      });

      test('a ClusterEntry on top is the drill scope', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(panelStackProvider.notifier).push(clusterEntry('s1'));

        expect(container.read(mapDirectorProvider).drillScope?.leaderId, 's1');
      });

      test(
        'a ClusterEntry under a post-detail entry stays the drill scope',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);

          container.read(panelStackProvider.notifier)
            ..push(clusterEntry('s1'))
            ..push(
              const PostDetailEntry(
                hasPhoto: false,
                postId: 'p1',
                siblingIds: ['p1'],
                lat: 51.5,
                lng: -0.1,
              ),
            );

          expect(
            container.read(mapDirectorProvider).drillScope?.leaderId,
            's1',
          );
        },
      );

      test(
        'a deeper ClusterEntry loses to a shallower one — the topmost wins',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);

          container.read(panelStackProvider.notifier)
            ..push(clusterEntry('s1'))
            ..push(
              const PostDetailEntry(
                hasPhoto: false,
                postId: 'p1',
                siblingIds: ['p1'],
                lat: 51.5,
                lng: -0.1,
              ),
            )
            ..push(clusterEntry('s2'));

          expect(
            container.read(mapDirectorProvider).drillScope?.leaderId,
            's2',
          );
        },
      );

      test(
        'ClusterDrillScope equality is leaderId + element-wise memberIds',
        () {
          ClusterDrillScope scope(List<String> members) => ClusterDrillScope(
            leaderId: 's1',
            memberIds: members,
            leaderLat: 51.5,
            leaderLng: -0.1,
          );

          expect(scope(['a', 'b']), scope(['a', 'b']));
          expect(scope(['a', 'b']), isNot(scope(['a'])));
          expect(scope(['a', 'b']), isNot(scope(['b', 'a'])));
        },
      );

      test(
        'a same-seed narrower drill pushed over its parent propagates through '
        'a drillScope select',
        () {
          final container = ProviderContainer();
          addTearDown(container.dispose);

          ClusterEntry entryWith(List<String> memberIds) => ClusterEntry(
            leaderId: 's1',
            memberIds: memberIds,
            lat: 51.5,
            lng: -0.1,
            leaderLat: 51.5,
            leaderLng: -0.1,
          );

          // Observed the way clustersProvider consumes it — through a select
          // whose change detection is the scope's own ==. A plain read would
          // mask a leaderId-only equality: any push also changes the director's
          // top-entry watch and rebuilds it regardless.
          final seen = <ClusterDrillScope?>[];
          container.listen(
            mapDirectorProvider.select((d) => d.drillScope),
            (_, scope) => seen.add(scope),
          );

          // Reads flush the lazy provider graph after each push; whether the
          // listener fires is still decided by the select's == comparison.
          container
              .read(panelStackProvider.notifier)
              .push(entryWith(const ['p1', 'p2', 'p3']));
          container.read(mapDirectorProvider);
          container
              .read(panelStackProvider.notifier)
              .push(entryWith(const ['p1']));
          container.read(mapDirectorProvider);

          expect(seen, hasLength(2));
          expect(seen.last?.memberIds, ['p1']);
        },
      );
    });

    group('MapDirector equality', () {
      test('focalExtentMetres participates in == and hashCode', () {
        const withoutExtent = MapDirector(focalLat: 1, focalLng: 2);
        const withExtent = MapDirector(
          focalLat: 1,
          focalLng: 2,
          focalExtentMetres: 80,
        );
        const withDifferentExtent = MapDirector(
          focalLat: 1,
          focalLng: 2,
          focalExtentMetres: 200,
        );

        expect(withoutExtent, isNot(withExtent));
        expect(withExtent, isNot(withDifferentExtent));
        expect(
          const MapDirector(focalLat: 1, focalLng: 2, focalExtentMetres: 80),
          withExtent,
        );
      });
    });
  });
}
