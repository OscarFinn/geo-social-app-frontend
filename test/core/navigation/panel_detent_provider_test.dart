import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';

ProviderContainer _setup() {
  final c = ProviderContainer();
  addTearDown(c.dispose);
  return c;
}

void main() {
  group('panelDetentProvider', () {
    test('starts at large', () {
      final c = _setup();
      expect(c.read(panelDetentProvider), PanelDetent.large);
    });

    test('settle updates the detent', () {
      final c = _setup();
      c.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
      expect(c.read(panelDetentProvider), PanelDetent.medium);
    });

    test('settle with the current value is a no-op — no emission', () {
      final c = _setup();
      var count = 0;
      c.listen(panelDetentProvider, (_, _) => count++);
      c.read(panelDetentProvider.notifier).settle(PanelDetent.large);
      expect(count, 0);
    });

    test('settle emits on each distinct change', () {
      final c = _setup();
      final emissions = <PanelDetent>[];
      c.listen(panelDetentProvider, (_, next) => emissions.add(next));
      c.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
      c.read(panelDetentProvider.notifier).settle(PanelDetent.large);
      c.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
      expect(emissions, [
        PanelDetent.medium,
        PanelDetent.large,
        PanelDetent.medium,
      ]);
    });
  });

  group('panelDetentRequestProvider', () {
    test('starts null (no pending request)', () {
      final c = _setup();
      expect(c.read(panelDetentRequestProvider), isNull);
    });

    test('request sets the pending detent', () {
      final c = _setup();
      c.read(panelDetentRequestProvider.notifier).request(PanelDetent.large);
      expect(c.read(panelDetentRequestProvider), PanelDetent.large);
    });

    test('clear resets to null', () {
      final c = _setup();
      c.read(panelDetentRequestProvider.notifier).request(PanelDetent.large);
      c.read(panelDetentRequestProvider.notifier).clear();
      expect(c.read(panelDetentRequestProvider), isNull);
    });

    test('requesting the same detent twice emits twice — each tap is a '
        'fresh bid, not a state comparison', () {
      final c = _setup();
      final n = c.read(panelDetentRequestProvider.notifier);
      final emissions = <PanelDetent?>[];
      c.listen(panelDetentRequestProvider, (_, next) => emissions.add(next));
      n.request(PanelDetent.large);
      n.clear();
      n.request(PanelDetent.large);
      expect(emissions, [PanelDetent.large, null, PanelDetent.large]);
    });
  });
}
