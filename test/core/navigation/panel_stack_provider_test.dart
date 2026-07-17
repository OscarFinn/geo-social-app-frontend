import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';

import '../../support/fixtures.dart';


ProviderContainer _setup() {
  final c = ProviderContainer();
  addTearDown(c.dispose);
  return c;
}

void main() {
  group('PanelStackNotifier', () {
    test('starts empty (browse)', () {
      final c = _setup();
      expect(c.read(panelStackProvider), isEmpty);
    });

    test('push adds an entry to the top', () {
      final c = _setup();
      c.read(panelStackProvider.notifier).push(const ProfileEntry());
      expect(c.read(panelStackProvider), const [ProfileEntry()]);
    });

    test('push stacks distinct entries in order', () {
      final c = _setup();
      final n = c.read(panelStackProvider.notifier);
      n.push(const ProfileEntry());
      n.push(const FriendsEntry());
      expect(c.read(panelStackProvider), const [ProfileEntry(), FriendsEntry()]);
    });

    test('re-pushing the current top is a no-op (no duplicate, no emission)', () {
      final c = _setup();
      final n = c.read(panelStackProvider.notifier);
      n.push(const FriendsEntry());
      var count = 0;
      c.listen(panelStackProvider, (_, _) => count++);
      n.push(const FriendsEntry());
      expect(c.read(panelStackProvider), const [FriendsEntry()]);
      expect(count, 0);
    });

    test('pushing an entry equal to a non-top entry still pushes (A→B→A loops allowed)', () {
      final c = _setup();
      final n = c.read(panelStackProvider.notifier);
      n.push(const UserProfileEntry('a'));
      n.push(const UserProfileEntry('b'));
      n.push(const UserProfileEntry('a'));
      expect(
        c.read(panelStackProvider),
        const [UserProfileEntry('a'), UserProfileEntry('b'), UserProfileEntry('a')],
      );
    });

    test('pop removes the top entry', () {
      final c = _setup();
      final n = c.read(panelStackProvider.notifier);
      n.push(const ProfileEntry());
      n.push(const FriendsEntry());
      n.pop();
      expect(c.read(panelStackProvider), const [ProfileEntry()]);
    });

    test('pop on an empty stack is a no-op (no emission)', () {
      final c = _setup();
      var count = 0;
      c.listen(panelStackProvider, (_, _) => count++);
      c.read(panelStackProvider.notifier).pop();
      expect(c.read(panelStackProvider), isEmpty);
      expect(count, 0);
    });

    test('collapse clears the whole stack', () {
      final c = _setup();
      final n = c.read(panelStackProvider.notifier);
      n.push(const ProfileEntry());
      n.push(const FriendsEntry());
      n.collapse();
      expect(c.read(panelStackProvider), isEmpty);
    });

    test('collapse on an empty stack is a no-op (no emission)', () {
      final c = _setup();
      var count = 0;
      c.listen(panelStackProvider, (_, _) => count++);
      c.read(panelStackProvider.notifier).collapse();
      expect(count, 0);
    });

    test('UserProfileEntry equality is by userId', () {
      expect(const UserProfileEntry('x'), const UserProfileEntry('x'));
      expect(const UserProfileEntry('x'), isNot(const UserProfileEntry('y')));
    });

    test('replaceTop swaps the top entry, depth unchanged', () {
      final c = _setup();
      final n = c.read(panelStackProvider.notifier);
      n.push(const UserProfileEntry('a'));
      n.push(const UserProfileEntry('b'));
      n.replaceTop(const UserProfileEntry('c'));
      expect(
        c.read(panelStackProvider),
        const [UserProfileEntry('a'), UserProfileEntry('c')],
      );
    });

    test('replaceTop on an empty stack is a no-op (no emission)', () {
      final c = _setup();
      var count = 0;
      c.listen(panelStackProvider, (_, _) => count++);
      c.read(panelStackProvider.notifier).replaceTop(const UserProfileEntry('a'));
      expect(c.read(panelStackProvider), isEmpty);
      expect(count, 0);
    });

    test('replaceTop emits exactly one state change', () {
      final c = _setup();
      final n = c.read(panelStackProvider.notifier);
      n.push(const UserProfileEntry('a'));
      n.push(const UserProfileEntry('b'));
      var count = 0;
      c.listen(panelStackProvider, (_, _) => count++);
      n.replaceTop(const UserProfileEntry('c'));
      expect(count, 1);
    });
  });

  group('PostDetailEntry equality', () {
    test('same postId but different siblingIds/lat/lng are equal', () {
      expect(
        const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1', 'p2'],
          lat: 1,
          lng: 1,
        ),
        const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1', 'p2', 'p3'],
          lat: 2,
          lng: 2,
        ),
      );
    });

    test('different postId is not equal', () {
      expect(
        const PostDetailEntry(postId: 'p1', siblingIds: [], lat: 0, lng: 0),
        isNot(
          const PostDetailEntry(postId: 'p2', siblingIds: [], lat: 0, lng: 0),
        ),
      );
    });
  });

  group('PanelEntry.anchorMode', () {
    test('profile entries are anchored (about a place)', () {
      expect(const ProfileEntry().anchorMode, AnchorMode.anchored);
      expect(const UserProfileEntry('a').anchorMode, AnchorMode.anchored);
    });

    test('no-spatial-subject entries are free', () {
      expect(const FriendsEntry().anchorMode, AnchorMode.free);
      expect(const DraftsEntry().anchorMode, AnchorMode.free);
      expect(const RecentlyDeletedEntry().anchorMode, AnchorMode.free);
      expect(const EditProfileEntry().anchorMode, AnchorMode.free);
      expect(const UserSearchEntry().anchorMode, AnchorMode.free);
      expect(
        const AuthGateEntry(reason: 'vote').anchorMode,
        AnchorMode.free,
      );
    });

    test('flow surfaces that redefine the map as a diagram are scene', () {
      expect(
        const ClusterEntry(
          seedId: 's',
          memberIds: [],
          lat: 0,
          lng: 0,
          seedLat: 0,
          seedLng: 0,
          openBin: 13,
        ).anchorMode,
        AnchorMode.scene,
      );
      expect(const CreatePostEntry().anchorMode, AnchorMode.scene);
    });

    test('post detail is anchored (about the post\'s pin)', () {
      expect(
        const PostDetailEntry(postId: 'p1', siblingIds: [], lat: 0, lng: 0)
            .anchorMode,
        AnchorMode.anchored,
      );
    });
  });

  group('PanelEntry.supportedDetents', () {
    test('defaults to [medium, large]', () {
      // Any entry that does not override the default.
      expect(
        const FriendsEntry().supportedDetents,
        [PanelDetent.medium, PanelDetent.large],
      );
    });

    test('ClusterEntry supports [medium, large] (location awareness is structural)', () {
      expect(
        const ClusterEntry(seedId: 's', memberIds: [], lat: 0, lng: 0, seedLat: 0, seedLng: 0, openBin: 13)
            .supportedDetents,
        [PanelDetent.medium, PanelDetent.large],
      );
    });

    test('fresh CreatePostEntry only supports large (pill handles pre-compose stage)', () {
      expect(
        const CreatePostEntry().supportedDetents,
        [PanelDetent.large],
      );
    });

    test('draft-edit CreatePostEntry only supports large (no peek, no pin step)', () {
      expect(
        CreatePostEntry(draft: buildPost(id: 'd1')).supportedDetents,
        [PanelDetent.large],
      );
    });

    test('AuthGateEntry only supports medium (no small detent exists)', () {
      expect(
        const AuthGateEntry(reason: 'vote').supportedDetents,
        [PanelDetent.medium],
      );
    });

    test('PostDetailEntry supports [large, full] (reading, no compact peek)', () {
      expect(
        const PostDetailEntry(postId: 'p1', siblingIds: [], lat: 0, lng: 0)
            .supportedDetents,
        [PanelDetent.large, PanelDetent.full],
      );
    });
  });

  group('PanelEntry.initialDetent', () {
    test('defaults to the last supported detent', () {
      expect(const FriendsEntry().initialDetent, PanelDetent.large);
      expect(
        const ClusterEntry(seedId: 's', memberIds: [], lat: 0, lng: 0, seedLat: 0, seedLng: 0, openBin: 13)
            .initialDetent,
        PanelDetent.large,
      );
    });

    test('fresh CreatePostEntry opens at compose (large)', () {
      expect(const CreatePostEntry().initialDetent, PanelDetent.large);
    });

    test('draft-edit CreatePostEntry opens straight at compose', () {
      expect(
        CreatePostEntry(draft: buildPost(id: 'd1')).initialDetent,
        PanelDetent.large,
      );
    });

    test('AuthGateEntry opens at medium', () {
      expect(const AuthGateEntry(reason: 'vote').initialDetent, PanelDetent.medium);
    });

    test('PostDetailEntry opens at large (never straight to full-screen reading)', () {
      expect(
        const PostDetailEntry(postId: 'p1', siblingIds: [], lat: 0, lng: 0)
            .initialDetent,
        PanelDetent.large,
      );
    });
  });

  group('PanelEntry.honoursRememberedDetent', () {
    test('defaults to true', () {
      expect(const FriendsEntry().honoursRememberedDetent, isTrue);
      expect(
        const ClusterEntry(seedId: 's', memberIds: [], lat: 0, lng: 0, seedLat: 0, seedLng: 0, openBin: 13)
            .honoursRememberedDetent,
        isTrue,
      );
      expect(
        const PostDetailEntry(postId: 'p1', siblingIds: [], lat: 0, lng: 0)
            .honoursRememberedDetent,
        isTrue,
      );
    });

    test('fresh CreatePostEntry ignores remembered detent (must peek first)', () {
      expect(const CreatePostEntry().honoursRememberedDetent, isFalse);
    });

    test('draft-edit CreatePostEntry does not honour remembered detent (always opens at large)', () {
      expect(CreatePostEntry(draft: buildPost(id: 'd1')).honoursRememberedDetent, isFalse);
    });

    test('AuthGateEntry does not honour remembered detent (always opens at medium)', () {
      expect(const AuthGateEntry(reason: 'vote').honoursRememberedDetent, isFalse);
    });
  });
}
