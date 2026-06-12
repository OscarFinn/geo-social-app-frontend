import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/clustering/zoom_radius.dart';
import 'package:geo_social/models/filter_state.dart';
import 'package:geo_social/providers/sources/feed_provider.dart';
import 'package:geo_social/providers/scene/map_mode_provider.dart';

// ── Helpers ───────────────────────────────────────────────────────────────────

FeedKey _key(String cell) => (
      cell: cell,
      resolution: 9,
      lat: 51.5,
      lng: -0.1,
      filter: const FilterState(),
    );

ProviderContainer _setup() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return container;
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('MapModeNotifier', () {
    test('starts in BrowseMode', () {
      final c = _setup();
      expect(c.read(mapModeProvider), isA<BrowseMode>());
    });

    test('toBrowse transitions from any mode to BrowseMode', () {
      final c = _setup();
      c.read(mapModeProvider.notifier).toProfile();
      c.read(mapModeProvider.notifier).toBrowse();
      expect(c.read(mapModeProvider), isA<BrowseMode>());
    });

    test('toProfile transitions to ProfilePanelMode', () {
      final c = _setup();
      c.read(mapModeProvider.notifier).toProfile();
      expect(c.read(mapModeProvider), isA<ProfilePanelMode>());
    });

    test('toCell transitions to CellPanelMode with correct feedKey', () {
      final c = _setup();
      final key = _key('abc');
      c.read(mapModeProvider.notifier).toCell(feedKey: key);
      final mode = c.read(mapModeProvider);
      expect(mode, isA<CellPanelMode>());
      expect((mode as CellPanelMode).feedKey, key);
      expect(mode.openInCardMode, isFalse);
      expect(mode.activePostId, isNull);
    });

    test('toCell with openInCardMode and activePostId', () {
      final c = _setup();
      final key = _key('abc');
      c.read(mapModeProvider.notifier).toCell(
            feedKey: key,
            activePostId: 'p1',
            openInCardMode: true,
          );
      final mode = c.read(mapModeProvider) as CellPanelMode;
      expect(mode.openInCardMode, isTrue);
      expect(mode.activePostId, 'p1');
    });

    test('identical toBrowse after toBrowse produces zero notifications', () {
      final c = _setup();
      var count = 0;
      c.listen(mapModeProvider, (_, _) => count++);
      c.read(mapModeProvider.notifier).toBrowse(); // already in BrowseMode
      expect(count, 0);
    });

    test('identical toProfile after toProfile produces zero notifications', () {
      final c = _setup();
      c.read(mapModeProvider.notifier).toProfile();
      var count = 0;
      c.listen(mapModeProvider, (_, _) => count++);
      c.read(mapModeProvider.notifier).toProfile();
      expect(count, 0);
    });

    test('identical toCell with same feedKey produces zero notifications', () {
      final c = _setup();
      final key = _key('abc');
      c.read(mapModeProvider.notifier).toCell(feedKey: key);
      var count = 0;
      c.listen(mapModeProvider, (_, _) => count++);
      c.read(mapModeProvider.notifier).toCell(feedKey: key);
      expect(count, 0);
    });

    test('setActivePost updates activePostId within CellPanelMode', () {
      final c = _setup();
      c.read(mapModeProvider.notifier).toCell(feedKey: _key('abc'));
      c.read(mapModeProvider.notifier).setActivePost('p1');
      expect((c.read(mapModeProvider) as CellPanelMode).activePostId, 'p1');
    });
  });

  group('ZoomBinNotifier', () {
    test('starts at the initial-zoom bin', () {
      final c = _setup();
      expect(c.read(zoomBinProvider), zoomBin(kInitialZoom));
    });

    test('update to a different bin emits a notification', () {
      final c = _setup();
      var count = 0;
      c.listen(zoomBinProvider, (_, _) => count++);
      c.read(zoomBinProvider.notifier).update(14);
      expect(count, 1);
      expect(c.read(zoomBinProvider), 14);
    });

    test('update to the same bin produces zero notifications', () {
      final c = _setup();
      c.read(zoomBinProvider.notifier).update(14);
      var count = 0;
      c.listen(zoomBinProvider, (_, _) => count++);
      c.read(zoomBinProvider.notifier).update(14);
      expect(count, 0);
    });
  });
}
