import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/band_planner.dart';

// Expected numbers below are computed independently (not derived from the
// implementation) from the agreed algorithm: payloadTime = rtt - serverTime -
// healthRtt (floor 1); throughput += payloadBytes/payloadTime; density +=
// payloadBytes/area; timeBudget = targetRtt - healthRtt - predicted
// serverTime (floor 50); byteBudget = timeBudget * throughput; nextArea =
// byteBudget / density, growth-capped at 1.3x the previous band's area;
// outer = sqrt(prevOuter^2 + nextArea/pi), clamped to [minOuter, maxOuter].
// healthRtt defaults to a seeded 20ms until fed real samples.

void main() {
  group('BandPlanner.nextOuter', () {
    test(
      'first call sets throughput/density/serverTime directly from the sample',
      () {
        final planner = BandPlanner();

        final outer = planner.nextOuter(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          targetRttMs: 520,
        );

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
      final outer1 = planner.nextOuter(
        rttMs: 400,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        targetRttMs: 1000,
      );
      final outer2 = planner.nextOuter(
        rttMs: 350,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        targetRttMs: 1000,
      );

      expect(outer1, closeTo(316.29140036282536, 1e-6));
      expect(outer2, closeTo(453.3403467512879, 1e-6));
      expect(outer2, greaterThan(outer1));
    });

    test('ring shrinks when rtt exceeds target', () {
      final planner = BandPlanner();
      final outer1 = planner.nextOuter(
        rttMs: 400,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        targetRttMs: 1000,
      );
      final outer2 = planner.nextOuter(
        rttMs: 900,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        targetRttMs: 1000,
      );

      expect(outer1, closeTo(316.29140036282536, 1e-6));
      expect(outer2, closeTo(429.00863458659956, 1e-6));
      // the ring only ever extends outward, but the increment it adds shrinks.
      final area1 = outer1 * outer1;
      final area2delta = outer2 * outer2 - area1;
      expect(area2delta, lessThan(area1));
    });

    test('growth is capped at 1.3x the previous band area', () {
      final planner = BandPlanner();
      final outer1 = planner.nextOuter(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        targetRttMs: 520,
      );
      // Second call slashes rtt and inflates the target, so the uncapped
      // budget would want a much bigger ring than 1.3x allows.
      final outer2 = planner.nextOuter(
        rttMs: 120,
        serverTimeMs: 20,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        targetRttMs: 2000,
      );

      expect(outer1, closeTo(265.9615202676218, 1e-6));
      expect(outer2, closeTo(403.3506162199936, 1e-6));
    });

    test('shrink is not capped by the growth limit', () {
      final planner = BandPlanner();
      planner.nextOuter(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 36000,
        areaFetchedM2: 180000,
        targetRttMs: 520,
      );
      // Second call blows the rtt budget hard (serverTime spikes), forcing
      // a shrink well below the first band's area — nowhere near the 1.3x
      // growth cap, since that cap never restricts a shrink.
      final outer2 = planner.nextOuter(
        rttMs: 5000,
        serverTimeMs: 4900,
        payloadBytes: 36000,
        areaFetchedM2: 180000,
        targetRttMs: 520,
      );

      expect(outer2, closeTo(384.98446819881906, 1e-6));
    });

    test(
      'payload time floors at 1ms when server + health time exceeds rtt',
      () {
        final planner = BandPlanner();
        planner.nextOuter(
          rttMs: 50,
          serverTimeMs: 60,
          payloadBytes: 1000,
          areaFetchedM2: 10000,
          targetRttMs: 500,
        );

        // rtt - serverTime - health = 50 - 60 - 20 = -30, floored to 1.
        expect(planner.throughput.value, closeTo(1000.0, 1e-9));
      },
    );

    test(
      'zero fetched area guards density from updating and falls back to minOuter',
      () {
        final planner = BandPlanner();
        final outer = planner.nextOuter(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 1000,
          areaFetchedM2: 0,
          targetRttMs: 500,
        );

        expect(planner.density.value, isNull);
        expect(outer, closeTo(80.0, 1e-9));
      },
    );

    test('outer radius is clamped to maxOuter', () {
      final planner = BandPlanner();
      final outer = planner.nextOuter(
        rttMs: 520,
        serverTimeMs: 100,
        payloadBytes: 200000,
        areaFetchedM2: 200000000,
        targetRttMs: 100000,
      );

      expect(outer, 500.0);
    });

    test('outer radius is clamped to minOuter', () {
      final planner = BandPlanner();
      final outer = planner.nextOuter(
        rttMs: 570,
        serverTimeMs: 450,
        payloadBytes: 20000,
        areaFetchedM2: 20000,
        targetRttMs: 500,
      );

      expect(outer, 80.0);
    });

    test('minOuter/maxOuter are tunable fields', () {
      final planner = BandPlanner(minOuter: 100, maxOuter: 1000);
      expect(planner.minOuter, 100);
      expect(planner.maxOuter, 1000);
    });
  });

  group('BandPlanner.resetDensity', () {
    test(
      'clears density and restarts the band walk, leaving network/server stats intact',
      () {
        final planner = BandPlanner();
        planner.nextOuter(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          targetRttMs: 520,
        );

        planner.resetDensity();

        expect(planner.density.value, isNull);
        expect(planner.throughput.value, closeTo(200.0, 1e-9));
        expect(planner.serverTime.value, closeTo(100.0, 1e-9));
        expect(planner.healthRtt.value, closeTo(20.0, 1e-9));

        // Repeating the exact same fetch reproduces the exact same first-ring
        // result, proving the growth cap and outer walk both restarted from
        // scratch rather than carrying over the pre-reset band history.
        final outer = planner.nextOuter(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          targetRttMs: 520,
        );
        expect(outer, closeTo(356.8248232305542, 1e-6));
      },
    );
  });

  group('BandPlanner.reset', () {
    test(
      'clears every smoothed stat and the band walk, reseeding healthRtt',
      () {
        final planner = BandPlanner();
        planner.nextOuter(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 360000,
          areaFetchedM2: 1800000,
          targetRttMs: 520,
        );

        planner.reset();

        expect(planner.throughput.value, isNull);
        expect(planner.density.value, isNull);
        expect(planner.serverTime.value, isNull);
        expect(planner.healthRtt.value, closeTo(20.0, 1e-9));
      },
    );
  });

  group('BandPlanner.feedHealthRttSample', () {
    test('updates healthRtt via the smoothed average', () {
      final planner = BandPlanner();
      expect(planner.healthRtt.value, closeTo(20.0, 1e-9));

      planner.feedHealthRttSample(40.0);

      // healthRtt alpha 0.3: 0.3*40 + 0.7*20 = 26.0
      expect(planner.healthRtt.value, closeTo(26.0, 1e-9));
    });
  });
}
