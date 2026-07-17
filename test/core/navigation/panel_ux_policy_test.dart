import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';

void main() {
  group('PanelUxPolicy.fractionFor', () {
    // Tunables are injected explicitly — tests never pin production defaults.
    const policy = PanelUxPolicy(mediumFraction: 0.4, largeFraction: 0.8);

    test('medium and large return the injected fractions', () {
      expect(
        policy.fractionFor(PanelDetent.medium, screenHeight: 800, topInset: 40),
        0.4,
      );
      expect(
        policy.fractionFor(PanelDetent.large, screenHeight: 800, topInset: 40),
        0.8,
      );
    });

    test('full is the screen minus the top safe-area inset', () {
      expect(
        policy.fractionFor(PanelDetent.full, screenHeight: 800, topInset: 40),
        (800 - 40) / 800,
      );
    });

    test('full with no inset is the whole screen', () {
      expect(
        policy.fractionFor(PanelDetent.full, screenHeight: 800, topInset: 0),
        1.0,
      );
    });

    test('detents order medium < large < full', () {
      double f(PanelDetent d) =>
          policy.fractionFor(d, screenHeight: 800, topInset: 40);
      expect(f(PanelDetent.medium), lessThan(f(PanelDetent.large)));
      expect(f(PanelDetent.large), lessThan(f(PanelDetent.full)));
    });

    test('production defaults are sane fractions in (0, 1]', () {
      const defaults = PanelUxPolicy();
      for (final d in PanelDetent.values) {
        final f = defaults.fractionFor(d, screenHeight: 800, topInset: 40);
        expect(f, greaterThan(0));
        expect(f, lessThanOrEqualTo(1));
      }
    });
  });

  group('PanelUxPolicy.showsBack', () {
    test('back appears at the configured depth and deeper', () {
      const policy = PanelUxPolicy(backButtonMinDepth: 2);
      expect(policy.showsBack(1), isFalse);
      expect(policy.showsBack(2), isTrue);
      expect(policy.showsBack(3), isTrue);
    });

    test('depth 0 (browse) never shows back', () {
      const policy = PanelUxPolicy(backButtonMinDepth: 1);
      expect(policy.showsBack(0), isFalse);
    });
  });

  group('PanelUxPolicy.clampDetent', () {
    const policy = PanelUxPolicy();

    test('a supported detent is returned unchanged', () {
      expect(
        policy.clampDetent(
          PanelDetent.medium,
          const [PanelDetent.medium, PanelDetent.large],
        ),
        PanelDetent.medium,
      );
    });

    test('an unsupported detent clamps down to the nearest supported one', () {
      // Leaving a full-detent post for a cluster list lands at large.
      expect(
        policy.clampDetent(
          PanelDetent.full,
          const [PanelDetent.medium, PanelDetent.large],
        ),
        PanelDetent.large,
      );
    });

    test('an unsupported detent below the set clamps up to the smallest', () {
      expect(
        policy.clampDetent(PanelDetent.medium, const [PanelDetent.large]),
        PanelDetent.large,
      );
      expect(
        policy.clampDetent(
          PanelDetent.medium,
          const [PanelDetent.large, PanelDetent.full],
        ),
        PanelDetent.large,
      );
    });
  });
}
