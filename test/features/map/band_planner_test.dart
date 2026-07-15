import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/band_planner.dart';

// Expected numbers below are computed independently (not derived from the
// implementation) from the agreed algorithm: payloadTime = rtt - serverTime -
// healthRttMs (floor 1); throughput += payloadBytes/payloadTime; density +=
// payloadBytes/area — both updated by record(). planNext(targetRtt,
// healthRttMs:) then computes: timeBudget = targetRtt - healthRttMs -
// predicted serverTime (floor 50); byteBudget = timeBudget * throughput;
// nextArea = byteBudget / density, growth-capped at 1.3x the previous band's
// area; outer = sqrt(prevOuter^2 + nextArea/pi), clamped to [minOuter,
// maxOuter]. Until density has a sample, planNext short-circuits to the
// cold-start default instead of running the budget formula. Every test below
// passes healthRttMs: 20 explicitly — the numbers were computed with health =
// 20, matching what a real sweep would read from networkHealthProvider.

void main() {
  group('BandPlanner.record + planNext', () {
    test(
      'first record sets throughput/density/serverTime directly from the sample',
      () {
        final planner = BandPlanner();

        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          healthRttMs: 20,
        );
        final outer = planner.planNext(520, healthRttMs: 20);

        // payloadTime = 300 - 100 - 20 = 180; throughput = 36000/180 = 200
        expect(planner.throughput.value, closeTo(200.0, 1e-9));
        // density = 36000/180000 = 0.2
        expect(planner.density.value, closeTo(0.2, 1e-9));
        // serverTime = 100 (direct, first sample)
        expect(planner.serverTime.value, closeTo(100.0, 1e-9));
        expect(outer, closeTo(356.8248232305542, 1e-6));
      },
    );

    test('ring grows when rtt is comfortably under target', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 400,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
      );
      final outer1 = planner.planNext(1000, healthRttMs: 20);

      planner.record(
        rttMs: 350,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
      );
      final outer2 = planner.planNext(1000, healthRttMs: 20);

      expect(outer1, closeTo(316.29140036282536, 1e-6));
      expect(outer2, closeTo(453.3403467512879, 1e-6));
      expect(outer2, greaterThan(outer1));
    });

    test('ring shrinks when rtt exceeds target', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 400,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
      );
      final outer1 = planner.planNext(1000, healthRttMs: 20);

      planner.record(
        rttMs: 900,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
      );
      final outer2 = planner.planNext(1000, healthRttMs: 20);

      expect(outer1, closeTo(316.29140036282536, 1e-6));
      expect(outer2, closeTo(429.00863458659956, 1e-6));
      // the ring only ever extends outward, but the increment it adds shrinks.
      final area1 = outer1 * outer1;
      final area2delta = outer2 * outer2 - area1;
      expect(area2delta, lessThan(area1));
    });

    test('growth is capped at 1.3x the previous band area', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
      );
      final outer1 = planner.planNext(520, healthRttMs: 20);

      // Second call slashes rtt and inflates the target, so the uncapped
      // budget would want a much bigger ring than 1.3x allows.
      planner.record(
        rttMs: 120,
        serverTimeMs: 20,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
      );
      final outer2 = planner.planNext(2000, healthRttMs: 20);

      expect(outer1, closeTo(265.9615202676218, 1e-6));
      expect(outer2, closeTo(403.3506162199936, 1e-6));
    });

    test('shrink is not capped by the growth limit', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 36000,
        areaFetchedM2: 180000,
        healthRttMs: 20,
      );
      planner.planNext(520, healthRttMs: 20);

      // Second call blows the rtt budget hard (serverTime spikes), forcing
      // a shrink well below the first band's area — nowhere near the 1.3x
      // growth cap, since that cap never restricts a shrink.
      planner.record(
        rttMs: 5000,
        serverTimeMs: 4900,
        payloadBytes: 36000,
        areaFetchedM2: 180000,
        healthRttMs: 20,
      );
      final outer2 = planner.planNext(520, healthRttMs: 20);

      expect(outer2, closeTo(384.98446819881906, 1e-6));
    });

    test(
      'payload time floors at 1ms when server + health time exceeds rtt',
      () {
        final planner = BandPlanner();
        planner.record(
          rttMs: 50,
          serverTimeMs: 60,
          payloadBytes: 1000,
          areaFetchedM2: 10000,
          healthRttMs: 20,
        );

        // rtt - serverTime - health = 50 - 60 - 20 = -30, floored to 1.
        expect(planner.throughput.value, closeTo(1000.0, 1e-9));
      },
    );

    test('outer radius is clamped to maxOuter', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 520,
        serverTimeMs: 100,
        payloadBytes: 200000,
        areaFetchedM2: 200000000,
        healthRttMs: 20,
      );
      final outer = planner.planNext(100000, healthRttMs: 20);

      expect(outer, 500.0);
    });

    test('outer radius is clamped to minOuter', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 570,
        serverTimeMs: 450,
        payloadBytes: 20000,
        areaFetchedM2: 20000,
        healthRttMs: 20,
      );
      final outer = planner.planNext(500, healthRttMs: 20);

      expect(outer, 80.0);
    });

    test('minOuter/maxOuter/coldStartOuter are tunable fields', () {
      final planner = BandPlanner(
        minOuter: 100,
        maxOuter: 1000,
        coldStartOuter: 200,
      );
      expect(planner.minOuter, 100);
      expect(planner.maxOuter, 1000);
      expect(planner.coldStartOuter, 200);
    });
  });

  group('BandPlanner.planNext cold start', () {
    test('returns coldStartOuter when density has no sample yet', () {
      final planner = BandPlanner(coldStartOuter: 250);
      expect(planner.planNext(500, healthRttMs: 20), 250.0);
    });

    test('a defaulted coldStartOuter falls back to a real band bound', () {
      // The default is a tuning value, not a fixed contract — it only has to
      // be a usable band bound within [minOuter, maxOuter].
      final planner = BandPlanner();
      expect(
        planner.planNext(500, healthRttMs: 20),
        inInclusiveRange(planner.minOuter, planner.maxOuter),
      );
    });

    test('a lowered coldStartOuter (dense test rig) is honoured', () {
      final planner = BandPlanner(coldStartOuter: 80);
      expect(planner.planNext(500, healthRttMs: 20), 80.0);
    });

    test('a zero-area record leaves density unset, so the next plan is still cold-start', () {
      final planner = BandPlanner(coldStartOuter: 80);
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 1000,
        areaFetchedM2: 0,
        healthRttMs: 20,
      );

      expect(planner.density.value, isNull);
      expect(planner.planNext(500, healthRttMs: 20), 80.0);
    });

    test('a warm record after a cold-start band feeds a real budget for the next plan', () {
      final planner = BandPlanner(coldStartOuter: 80);
      final outer1 = planner.planNext(500, healthRttMs: 20);
      expect(outer1, 80.0);

      // Band 1's own annulus area is pi * 80^2 (inner 0) — the caller
      // computes this from the geometry it just fetched, same as the sweep
      // driver does.
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 36000,
        areaFetchedM2: 3.14159265358979 * 80 * 80,
        healthRttMs: 20,
      );
      final outer2 = planner.planNext(1000, healthRttMs: 20);

      expect(outer2, closeTo(121.32600710482481, 1e-4));
      expect(outer2, greaterThan(outer1));
    });
  });

  group('BandPlanner.resetDensity', () {
    test(
      'clears density and restarts the band walk, leaving network/server stats intact',
      () {
        final planner = BandPlanner();
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          healthRttMs: 20,
        );
        planner.planNext(520, healthRttMs: 20);

        planner.resetDensity();

        expect(planner.density.value, isNull);
        expect(planner.throughput.value, closeTo(200.0, 1e-9));
        expect(planner.serverTime.value, closeTo(100.0, 1e-9));
        expect(planner.currentOuter, 0.0);

        // Repeating the exact same fetch reproduces the exact same first-ring
        // result, proving the growth cap and outer walk both restarted from
        // scratch rather than carrying over the pre-reset band history.
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          healthRttMs: 20,
        );
        final outer = planner.planNext(520, healthRttMs: 20);
        expect(outer, closeTo(356.8248232305542, 1e-6));
      },
    );
  });

  group('BandPlanner.startSweep', () {
    test(
      'restarts the band walk but keeps every estimator, including density',
      () {
        final planner = BandPlanner();
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          healthRttMs: 20,
        );
        planner.planNext(520, healthRttMs: 20);

        planner.startSweep();

        expect(planner.currentOuter, 0.0);
        expect(planner.density.value, closeTo(0.2, 1e-9));
        expect(planner.throughput.value, closeTo(200.0, 1e-9));
        expect(planner.serverTime.value, closeTo(100.0, 1e-9));

        // Density survived, so this is not a cold start: the very next plan
        // uses the warm budget formula, not coldStartOuter.
        final outer = planner.planNext(520, healthRttMs: 20);
        expect(outer, closeTo(356.8248232305542, 1e-6));
      },
    );
  });

  group('BandPlanner.reset', () {
    test(
      'clears every smoothed stat and the band walk',
      () {
        final planner = BandPlanner();
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 360000,
          areaFetchedM2: 1800000,
          healthRttMs: 20,
        );
        planner.planNext(520, healthRttMs: 20);

        planner.reset();

        expect(planner.throughput.value, isNull);
        expect(planner.density.value, isNull);
        expect(planner.serverTime.value, isNull);
        expect(planner.currentOuter, 0.0);
      },
    );
  });
}
