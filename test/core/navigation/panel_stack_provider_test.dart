import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_height_provider.dart';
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
  });

  group('PanelEntry.supportedHeights', () {
    test('defaults to [large] only', () {
      // Any entry that does not override the default.
      expect(
        const FriendsEntry().supportedHeights,
        [PanelHeight.large],
      );
    });

    test('ClusterEntry only supports large (card gestures conflict with drag)', () {
      expect(
        const ClusterEntry(seedId: 's', memberIds: [], lat: 0, lng: 0, seedLat: 0, seedLng: 0, openBin: 13)
            .supportedHeights,
        [PanelHeight.large],
      );
    });

    test('fresh CreatePostEntry only supports large (pill handles pre-compose stage)', () {
      expect(
        const CreatePostEntry().supportedHeights,
        [PanelHeight.large],
      );
    });

    test('draft-edit CreatePostEntry only supports large (no peek, no pin step)', () {
      expect(
        CreatePostEntry(draft: buildPost(id: 'd1')).supportedHeights,
        [PanelHeight.large],
      );
    });
  });

  group('PanelEntry.initialHeight', () {
    test('defaults to the last supported height', () {
      expect(const FriendsEntry().initialHeight, PanelHeight.large);
      expect(
        const ClusterEntry(seedId: 's', memberIds: [], lat: 0, lng: 0, seedLat: 0, seedLng: 0, openBin: 13)
            .initialHeight,
        PanelHeight.large,
      );
    });

    test('fresh CreatePostEntry opens at compose (large)', () {
      expect(const CreatePostEntry().initialHeight, PanelHeight.large);
    });

    test('draft-edit CreatePostEntry opens straight at compose', () {
      expect(
        CreatePostEntry(draft: buildPost(id: 'd1')).initialHeight,
        PanelHeight.large,
      );
    });
  });

  group('PanelEntry.honoursRememberedHeight', () {
    test('defaults to true', () {
      expect(const FriendsEntry().honoursRememberedHeight, isTrue);
      expect(
        const ClusterEntry(seedId: 's', memberIds: [], lat: 0, lng: 0, seedLat: 0, seedLng: 0, openBin: 13)
            .honoursRememberedHeight,
        isTrue,
      );
    });

    test('fresh CreatePostEntry ignores remembered height (must peek first)', () {
      expect(const CreatePostEntry().honoursRememberedHeight, isFalse);
    });

    test('draft-edit CreatePostEntry does not honour remembered height (always opens at large)', () {
      expect(CreatePostEntry(draft: buildPost(id: 'd1')).honoursRememberedHeight, isFalse);
    });
  });

  group('PanelEntry.heightLocked', () {
    test('ClusterEntry is height-locked', () {
      expect(
        const ClusterEntry(seedId: 's', memberIds: [], lat: 0, lng: 0, seedLat: 0, seedLng: 0, openBin: 13)
            .heightLocked,
        isTrue,
      );
    });

    test('other entries are not height-locked', () {
      expect(const FriendsEntry().heightLocked, isFalse);
      expect(const DraftsEntry().heightLocked, isFalse);
      expect(const ProfileEntry().heightLocked, isFalse);
      expect(const CreatePostEntry().heightLocked, isFalse);
    });
  });
}
