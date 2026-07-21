import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';

void main() {
  group('PanelUxPolicy.fractionFor', () {
    // Tunables are injected explicitly — tests never pin production defaults.
    const policy = PanelUxPolicy(mediumFraction: 0.4, largeFraction: 0.8);

    test('medium and large return the injected fractions', () {
      expect(policy.fractionFor(PanelDetent.medium), 0.4);
      expect(policy.fractionFor(PanelDetent.large), 0.8);
    });

    test('detents order medium < large', () {
      const aspect = PanelUxPolicy(mediumFraction: 0.4, largeFraction: 0.8);
      expect(
        aspect.fractionFor(PanelDetent.medium),
        lessThan(aspect.fractionFor(PanelDetent.large)),
      );
    });

    test('production defaults are sane fractions in (0, 1]', () {
      const defaults = PanelUxPolicy();
      for (final d in PanelDetent.values) {
        final f = defaults.fractionFor(d);
        expect(f, greaterThan(0));
        expect(f, lessThanOrEqualTo(1));
      }
    });
  });

  group('PanelUxPolicy.contentAspect', () {
    // contentAspect/contentTextMinFraction now parameterize medium's content
    // mode (owned by map_screen.dart's per-entry fraction math) rather than a
    // detent of their own — the policy still carries the tunables themselves.
    test('is constructor-settable', () {
      const policy = PanelUxPolicy(contentAspect: 0.6);
      expect(policy.contentAspect, 0.6);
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
        policy.clampDetent(PanelDetent.medium, const [
          PanelDetent.medium,
          PanelDetent.large,
        ]),
        PanelDetent.medium,
      );
    });

    test('an unsupported detent below the set clamps up to the smallest', () {
      expect(
        policy.clampDetent(PanelDetent.medium, const [PanelDetent.large]),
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

      expect(
        policy.mapGesturesLive(AnchorMode.free, PanelDetent.medium),
        isTrue,
      );
      expect(
        policy.mapGesturesLive(AnchorMode.free, PanelDetent.large),
        isFalse,
      );

      expect(
        policy.mapGesturesLive(AnchorMode.anchored, PanelDetent.medium),
        isTrue,
      );
      expect(
        policy.mapGesturesLive(AnchorMode.anchored, PanelDetent.large),
        isFalse,
      );
    });

    test('a wider panLiveDetents set makes large live too', () {
      const policy = PanelUxPolicy(
        panLiveDetents: {PanelDetent.medium, PanelDetent.large},
      );

      expect(
        policy.mapGesturesLive(AnchorMode.free, PanelDetent.large),
        isTrue,
      );
      expect(
        policy.mapGesturesLive(AnchorMode.anchored, PanelDetent.large),
        isTrue,
      );
    });

    test(
      'the production default keeps the map live at medium — every entry '
      'supports medium now, so the clamp in mapTapYield stays quiet there',
      () {
        const policy = PanelUxPolicy();
        expect(
          policy.mapGesturesLive(AnchorMode.free, PanelDetent.medium),
          isTrue,
        );
        expect(
          policy.mapGesturesLive(AnchorMode.anchored, PanelDetent.medium),
          isTrue,
        );
      },
    );
  });

  group('PanelUxPolicy.chromeScrimOpacity', () {
    test('is constructor-settable', () {
      const policy = PanelUxPolicy(chromeScrimOpacity: 0.6);
      expect(policy.chromeScrimOpacity, 0.6);
    });
  });

  group('PanelUxPolicy.contentTextMinFraction', () {
    test('defaults to 0.18', () {
      const policy = PanelUxPolicy();
      expect(policy.contentTextMinFraction, 0.18);
    });

    test('is constructor-settable', () {
      const policy = PanelUxPolicy(contentTextMinFraction: 0.25);
      expect(policy.contentTextMinFraction, 0.25);
    });
  });

  group('PanelUxPolicy.mapTapYield', () {
    test('scene never yields, at every detent', () {
      const policy = PanelUxPolicy();
      for (final d in PanelDetent.values) {
        expect(policy.mapTapYield(AnchorMode.scene, d), isNull);
      }
    });

    test('free/anchored at large yield to the injected target; medium is '
        'already live so it does not yield', () {
      const policy = PanelUxPolicy(
        panLiveDetents: {PanelDetent.medium},
        mapTapYieldTarget: PanelDetent.medium,
      );

      expect(
        policy.mapTapYield(AnchorMode.free, PanelDetent.large),
        PanelDetent.medium,
      );
      expect(policy.mapTapYield(AnchorMode.free, PanelDetent.medium), isNull);

      expect(
        policy.mapTapYield(AnchorMode.anchored, PanelDetent.large),
        PanelDetent.medium,
      );
      expect(
        policy.mapTapYield(AnchorMode.anchored, PanelDetent.medium),
        isNull,
      );
    });

    test('no yield at a detent where gestures are already live', () {
      const policy = PanelUxPolicy(
        panLiveDetents: {PanelDetent.medium, PanelDetent.large},
      );

      expect(policy.mapTapYield(AnchorMode.free, PanelDetent.large), isNull);
    });

    test(
      // Since every entry now supports medium, the target-not-supported case
      // this used to guard against (post detail landing below its floor)
      // can no longer happen — the clamp in map_screen.dart's yield path
      // stays defined but never actually clamps down anymore.
      'the yield target is medium regardless of the losing detent',
      () {
        const policy = PanelUxPolicy(
          panLiveDetents: {},
          mapTapYieldTarget: PanelDetent.medium,
        );

        expect(
          policy.mapTapYield(AnchorMode.free, PanelDetent.large),
          PanelDetent.medium,
        );
      },
    );
  });
}
