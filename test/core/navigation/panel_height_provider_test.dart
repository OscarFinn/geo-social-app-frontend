import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_height_provider.dart';

ProviderContainer _setup() {
  final c = ProviderContainer();
  addTearDown(c.dispose);
  return c;
}

void main() {
  group('panelHeightProvider', () {
    test('starts at large', () {
      final c = _setup();
      expect(c.read(panelHeightProvider), PanelHeight.large);
    });

    test('settle updates the height', () {
      final c = _setup();
      c.read(panelHeightProvider.notifier).settle(PanelHeight.small);
      expect(c.read(panelHeightProvider), PanelHeight.small);
    });

    test('settle with the current value is a no-op — no emission', () {
      final c = _setup();
      var count = 0;
      c.listen(panelHeightProvider, (_, _) => count++);
      c.read(panelHeightProvider.notifier).settle(PanelHeight.large);
      expect(count, 0);
    });

    test('settle emits on each distinct change', () {
      final c = _setup();
      final emissions = <PanelHeight>[];
      c.listen(panelHeightProvider, (_, next) => emissions.add(next));
      c.read(panelHeightProvider.notifier).settle(PanelHeight.small);
      c.read(panelHeightProvider.notifier).settle(PanelHeight.medium);
      c.read(panelHeightProvider.notifier).settle(PanelHeight.large);
      expect(emissions, [PanelHeight.small, PanelHeight.medium, PanelHeight.large]);
    });
  });

  group('PanelHeight fractions', () {
    test('small is 0.25', () => expect(PanelHeight.small.fraction, 0.25));
    test('medium is 0.45', () => expect(PanelHeight.medium.fraction, 0.45));
    test('large is 0.70', () => expect(PanelHeight.large.fraction, 0.70));
  });
}
