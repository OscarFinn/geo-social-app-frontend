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

  group('PanelUxPolicy.mapGesturesLive', () {
    // Scene-never-live is enum-shaped behaviour no tunable controls, so the
    // default constructor is fine here.
    test('scene is never live, at every detent', () {
      const policy = PanelUxPolicy();
      for (final d in PanelDetent.values) {
        expect(policy.mapGesturesLive(AnchorMode.scene, d), isFalse);
      }
    });

    test('free and anchored are live only at the injected panLiveDetents', () {
      const policy = PanelUxPolicy(panLiveDetents: {PanelDetent.medium});

      expect(policy.mapGesturesLive(AnchorMode.free, PanelDetent.medium), isTrue);
      expect(policy.mapGesturesLive(AnchorMode.free, PanelDetent.large), isFalse);
      expect(policy.mapGesturesLive(AnchorMode.free, PanelDetent.full), isFalse);

      expect(policy.mapGesturesLive(AnchorMode.anchored, PanelDetent.medium), isTrue);
      expect(policy.mapGesturesLive(AnchorMode.anchored, PanelDetent.large), isFalse);
      expect(policy.mapGesturesLive(AnchorMode.anchored, PanelDetent.full), isFalse);
    });

    test('a wider panLiveDetents set makes large live too', () {
      const policy = PanelUxPolicy(
        panLiveDetents: {PanelDetent.medium, PanelDetent.large},
      );

      expect(policy.mapGesturesLive(AnchorMode.free, PanelDetent.large), isTrue);
      expect(policy.mapGesturesLive(AnchorMode.anchored, PanelDetent.large), isTrue);
    });
  });

  group('PanelUxPolicy.chromeScrimOpacity', () {
    test('is constructor-settable', () {
      const policy = PanelUxPolicy(chromeScrimOpacity: 0.6);
      expect(policy.chromeScrimOpacity, 0.6);
    });
  });

  group('PanelUxPolicy.mapTapYield', () {
    test('scene never yields, at every detent', () {
      const policy = PanelUxPolicy();
      for (final d in PanelDetent.values) {
        expect(policy.mapTapYield(AnchorMode.scene, d), isNull);
      }
    });

    test(
      'free/anchored at large or full yield to the injected target; medium '
      'is already live so it does not yield',
      () {
        const policy = PanelUxPolicy(
          panLiveDetents: {PanelDetent.medium},
          mapTapYieldTarget: PanelDetent.medium,
        );

        expect(
          policy.mapTapYield(AnchorMode.free, PanelDetent.large),
          PanelDetent.medium,
        );
        expect(
          policy.mapTapYield(AnchorMode.free, PanelDetent.full),
          PanelDetent.medium,
        );
        expect(policy.mapTapYield(AnchorMode.free, PanelDetent.medium), isNull);

        expect(
          policy.mapTapYield(AnchorMode.anchored, PanelDetent.large),
          PanelDetent.medium,
        );
        expect(
          policy.mapTapYield(AnchorMode.anchored, PanelDetent.full),
          PanelDetent.medium,
        );
        expect(
          policy.mapTapYield(AnchorMode.anchored, PanelDetent.medium),
          isNull,
        );
      },
    );

    test('no yield at a detent where gestures are already live', () {
      const policy = PanelUxPolicy(
        panLiveDetents: {PanelDetent.medium, PanelDetent.large},
      );

      expect(policy.mapTapYield(AnchorMode.free, PanelDetent.large), isNull);
    });

    test(
      'a raised yield target only yields down from above it, never up',
      () {
        const policy = PanelUxPolicy(
          panLiveDetents: {PanelDetent.medium},
          mapTapYieldTarget: PanelDetent.large,
        );

        expect(
          policy.mapTapYield(AnchorMode.free, PanelDetent.full),
          PanelDetent.large,
        );
        // large == the target: stepping down would not move the sheet.
        expect(policy.mapTapYield(AnchorMode.free, PanelDetent.large), isNull);
        // medium is below the target and not live under this policy, but
        // yielding to large would raise the sheet, not step it down.
        expect(policy.mapTapYield(AnchorMode.free, PanelDetent.medium), isNull);
      },
    );
  });
}
