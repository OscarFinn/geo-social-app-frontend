import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/band_planner.dart';

// Expected numbers below are computed independently (not derived from the
// implementation) from the agreed algorithm: payloadTime = rtt - serverTime -
// healthRttMs (floor 1); throughput += payloadBytes/payloadTime; density +=
// payloadBytes/area — both updated by record() regardless of isFirstBand.
// serverTime is split: record(isFirstBand: true) feeds firstBandServerTime,
// record(isFirstBand: false) feeds laterBandServerTime, and the two never mix.
// planNext(targetRtt, healthRttMs:, isFirstBand:) then computes: timeBudget =
// targetRtt - healthRttMs - predicted serverTime (floor 50), where the
// predicted serverTime is read from the matching estimator (later-band falls
// back to firstBandServerTime only when laterBandServerTime has no sample
// yet); byteBudget = timeBudget * throughput; nextArea = byteBudget /
// density, growth-capped at growthCapFactor times the previous band's area
// (a constructor-settable field, production default 2.0 — tests that assert
// on the cap binding pass an explicit value so their hand-verified numbers
// never depend on that default); outer =
// sqrt(prevOuter^2 + nextArea/pi), clamped to [minOuter, maxOuter]. Until
// density has a sample, planNext short-circuits to the cold-start default
// instead of running the budget formula. Every test below passes
// healthRttMs: 20 explicitly — the numbers were computed with health = 20,
// matching what a real sweep would read from networkHealthProvider. Tests
// that aren't about the first/later split itself keep every record/planNext
// call in the same regime (isFirstBand: false throughout) so the arithmetic
// matches a single shared estimator, same as before the split.

void main() {
  group('BandPlanner.record + planNext', () {
    test(
      'first record sets throughput/density/laterBandServerTime directly from the sample',
      () {
        final planner = BandPlanner();

        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          healthRttMs: 20,
          isFirstBand: false,
        );
        final outer = planner.planNext(
          520,
          healthRttMs: 20,
          isFirstBand: false,
        );

        // payloadTime = 300 - 100 - 20 = 180; throughput = 36000/180 = 200
        expect(planner.throughput.value, closeTo(200.0, 1e-9));
        // density = 36000/180000 = 0.2
        expect(planner.density.value, closeTo(0.2, 1e-9));
        // laterBandServerTime = 100 (direct, first sample); firstBandServerTime
        // untouched by an isFirstBand: false record.
        expect(planner.laterBandServerTime.value, closeTo(100.0, 1e-9));
        expect(planner.firstBandServerTime.value, isNull);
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
        isFirstBand: false,
      );
      final outer1 = planner.planNext(
        1000,
        healthRttMs: 20,
        isFirstBand: false,
      );

      planner.record(
        rttMs: 350,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
        isFirstBand: false,
      );
      final outer2 = planner.planNext(
        1000,
        healthRttMs: 20,
        isFirstBand: false,
      );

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
        isFirstBand: false,
      );
      final outer1 = planner.planNext(
        1000,
        healthRttMs: 20,
        isFirstBand: false,
      );

      planner.record(
        rttMs: 900,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
        isFirstBand: false,
      );
      final outer2 = planner.planNext(
        1000,
        healthRttMs: 20,
        isFirstBand: false,
      );

      expect(outer1, closeTo(316.29140036282536, 1e-6));
      expect(outer2, closeTo(429.00863458659956, 1e-6));
      // the ring only ever extends outward, but the increment it adds shrinks.
      final area1 = outer1 * outer1;
      final area2delta = outer2 * outer2 - area1;
      expect(area2delta, lessThan(area1));
    });

    test(
      'growth is capped at growthCapFactor times the previous band area',
      () {
        final planner = BandPlanner(growthCapFactor: 1.3);
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 20000,
          areaFetchedM2: 100000,
          healthRttMs: 20,
          isFirstBand: false,
        );
        final outer1 = planner.planNext(
          520,
          healthRttMs: 20,
          isFirstBand: false,
        );

        // Second call slashes rtt and inflates the target, so the uncapped
        // budget would want a much bigger ring than 1.3x allows.
        planner.record(
          rttMs: 120,
          serverTimeMs: 20,
          payloadBytes: 20000,
          areaFetchedM2: 100000,
          healthRttMs: 20,
          isFirstBand: false,
        );
        final outer2 = planner.planNext(
          2000,
          healthRttMs: 20,
          isFirstBand: false,
        );

        expect(outer1, closeTo(265.9615202676218, 1e-6));
        expect(outer2, closeTo(403.3506162199936, 1e-6));
      },
    );

    test('shrink is not capped by the growth limit', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 36000,
        areaFetchedM2: 180000,
        healthRttMs: 20,
        isFirstBand: false,
      );
      planner.planNext(520, healthRttMs: 20, isFirstBand: false);

      // Second call blows the rtt budget hard (serverTime spikes), forcing
      // a shrink well below the first band's area — nowhere near the 1.3x
      // growth cap, since that cap never restricts a shrink.
      planner.record(
        rttMs: 5000,
        serverTimeMs: 4900,
        payloadBytes: 36000,
        areaFetchedM2: 180000,
        healthRttMs: 20,
        isFirstBand: false,
      );
      final outer2 = planner.planNext(520, healthRttMs: 20, isFirstBand: false);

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
          isFirstBand: false,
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
        isFirstBand: false,
      );
      final outer = planner.planNext(
        100000,
        healthRttMs: 20,
        isFirstBand: false,
      );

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
        isFirstBand: false,
      );
      final outer = planner.planNext(500, healthRttMs: 20, isFirstBand: false);

      expect(outer, 80.0);
    });

    test(
      'minOuter/maxOuter/coldStartOuter/growthCapFactor are tunable fields',
      () {
        final planner = BandPlanner(
          minOuter: 100,
          maxOuter: 1000,
          coldStartOuter: 200,
          growthCapFactor: 1.5,
        );
        expect(planner.minOuter, 100);
        expect(planner.maxOuter, 1000);
        expect(planner.coldStartOuter, 200);
        expect(planner.growthCapFactor, 1.5);
      },
    );
  });

  group('BandPlanner two-regime server-time split', () {
    test('a first-band sample does not move the later-band prediction', () {
      final planner = BandPlanner(maxOuter: 2000);

      // Huge first-band sample: cold-start-like cost, way outside a later
      // band's regime.
      planner.record(
        rttMs: 5000,
        serverTimeMs: 4900,
        payloadBytes: 100000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
        isFirstBand: true,
      );
      // Modest later-band sample.
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
        isFirstBand: false,
      );

      expect(planner.firstBandServerTime.value, closeTo(4900.0, 1e-9));
      expect(planner.laterBandServerTime.value, closeTo(100.0, 1e-9));

      // throughput: first sample 100000/80=1250 (direct); second sample
      // 20000/180=111.111..., blended at alpha 0.25:
      // 1250 + 0.25*(111.111... - 1250) = 965.277777...
      // density: first sample 1.0 (direct); second sample 0.2, blended at
      // alpha 0.3: 1.0 + 0.3*(0.2 - 1.0) = 0.76
      // predictedServerTime for a later-band plan = laterBandServerTime =
      // 100 (NOT the 4900 first-band sample).
      // timeBudget = max(50, 1000 - 20 - 100) = 880
      // byteBudget = 880 * 965.277777... = 849444.444444...
      // nextArea = 849444.444444... / 0.76 = 1117690.0584795...
      // outer = sqrt(0 + nextArea / pi) = 596.4660889802321
      final outer = planner.planNext(1000, healthRttMs: 20, isFirstBand: false);
      expect(outer, closeTo(596.4660889802321, 1e-6));
    });

    test('a later-band sample does not move the first-band prediction', () {
      final planner = BandPlanner(maxOuter: 2000);

      // Huge later-band sample.
      planner.record(
        rttMs: 5000,
        serverTimeMs: 4900,
        payloadBytes: 100000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
        isFirstBand: false,
      );
      // Modest first-band sample.
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 20000,
        areaFetchedM2: 100000,
        healthRttMs: 20,
        isFirstBand: true,
      );

      expect(planner.laterBandServerTime.value, closeTo(4900.0, 1e-9));
      expect(planner.firstBandServerTime.value, closeTo(100.0, 1e-9));

      // Same throughput/density arithmetic as the symmetric case above
      // (both estimators are regime-agnostic), so the same outer results
      // from budgeting off the matching (modest) first-band sample.
      final outer = planner.planNext(1000, healthRttMs: 20, isFirstBand: true);
      expect(outer, closeTo(596.4660889802321, 1e-6));
    });

    test(
      'the one-time fallback: a later-band plan with no laterBandServerTime sample uses firstBandServerTime',
      () {
        final planner = BandPlanner();
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          healthRttMs: 20,
          isFirstBand: true,
        );

        expect(planner.laterBandServerTime.value, isNull);

        // Same numbers as the very first test in this file, since the
        // fallback makes this later-band plan budget as if serverTime were
        // 100 either way.
        final outer = planner.planNext(
          520,
          healthRttMs: 20,
          isFirstBand: false,
        );
        expect(outer, closeTo(356.8248232305542, 1e-6));

        // planNext only reads estimators — the fallback does not write
        // laterBandServerTime.
        expect(planner.laterBandServerTime.value, isNull);
      },
    );
  });

  group('BandPlanner.planNext cold start', () {
    test('returns coldStartOuter when density has no sample yet', () {
      final planner = BandPlanner(coldStartOuter: 250);
      expect(planner.planNext(500, healthRttMs: 20, isFirstBand: false), 250.0);
    });

    test('a defaulted coldStartOuter falls back to a real band bound', () {
      // The default is a tuning value, not a fixed contract — it only has to
      // be a usable band bound within [minOuter, maxOuter].
      final planner = BandPlanner();
      expect(
        planner.planNext(500, healthRttMs: 20, isFirstBand: false),
        inInclusiveRange(planner.minOuter, planner.maxOuter),
      );
    });

    test('a lowered coldStartOuter (dense test rig) is honoured', () {
      final planner = BandPlanner(coldStartOuter: 80);
      expect(planner.planNext(500, healthRttMs: 20, isFirstBand: false), 80.0);
    });

    test(
      'a zero-area record leaves density unset, so the next plan is still cold-start',
      () {
        final planner = BandPlanner(coldStartOuter: 80);
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 1000,
          areaFetchedM2: 0,
          healthRttMs: 20,
          isFirstBand: false,
        );

        expect(planner.density.value, isNull);
        expect(
          planner.planNext(500, healthRttMs: 20, isFirstBand: false),
          80.0,
        );
      },
    );

    test(
      'a warm record after a cold-start band feeds a real budget for the next plan',
      () {
        // Pinned explicitly: a small cold-start annulus makes the growth cap
        // bind here too, so this test's numbers would otherwise silently
        // depend on the production growthCapFactor default.
        final planner = BandPlanner(coldStartOuter: 80, growthCapFactor: 1.3);
        final outer1 = planner.planNext(
          500,
          healthRttMs: 20,
          isFirstBand: false,
        );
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
          isFirstBand: false,
        );
        final outer2 = planner.planNext(
          1000,
          healthRttMs: 20,
          isFirstBand: false,
        );

        expect(outer2, closeTo(121.32600710482481, 1e-4));
        expect(outer2, greaterThan(outer1));
      },
    );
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
          isFirstBand: false,
        );
        planner.planNext(520, healthRttMs: 20, isFirstBand: false);

        planner.resetDensity();

        expect(planner.density.value, isNull);
        expect(planner.throughput.value, closeTo(200.0, 1e-9));
        expect(planner.laterBandServerTime.value, closeTo(100.0, 1e-9));
        expect(planner.currentOuter, 0.0);

        // resetDensity is a teleport concern, not a sweep boundary, so the
        // sweep totals accumulated so far survive it untouched.
        expect(planner.sweepStats.bands, 1);
        expect(planner.sweepStats.totalRttMs, closeTo(300.0, 1e-9));

        // Repeating the exact same fetch reproduces the exact same first-ring
        // result, proving the growth cap and outer walk both restarted from
        // scratch rather than carrying over the pre-reset band history.
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 36000,
          areaFetchedM2: 180000,
          healthRttMs: 20,
          isFirstBand: false,
        );
        final outer = planner.planNext(
          520,
          healthRttMs: 20,
          isFirstBand: false,
        );
        expect(outer, closeTo(356.8248232305542, 1e-6));
      },
    );

    test(
      'preserves both the first-band and later-band server-time estimators',
      () {
        final planner = BandPlanner();
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 1000,
          areaFetchedM2: 10000,
          healthRttMs: 20,
          isFirstBand: true,
        );
        planner.record(
          rttMs: 300,
          serverTimeMs: 80,
          payloadBytes: 1000,
          areaFetchedM2: 10000,
          healthRttMs: 20,
          isFirstBand: false,
        );

        planner.resetDensity();

        expect(planner.firstBandServerTime.value, closeTo(100.0, 1e-9));
        expect(planner.laterBandServerTime.value, closeTo(80.0, 1e-9));
        expect(planner.density.value, isNull);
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
          isFirstBand: false,
        );
        planner.planNext(520, healthRttMs: 20, isFirstBand: false);

        expect(planner.sweepStats.bands, 1);

        planner.startSweep();

        expect(planner.currentOuter, 0.0);
        expect(planner.density.value, closeTo(0.2, 1e-9));
        expect(planner.throughput.value, closeTo(200.0, 1e-9));
        expect(planner.laterBandServerTime.value, closeTo(100.0, 1e-9));

        // A new sweep is a new comparable unit, so its aggregate totals
        // restart from zero even though the estimators above survive.
        expect(planner.sweepStats.bands, 0);
        expect(planner.sweepStats.totalRttMs, 0.0);

        // Density survived, so this is not a cold start: the very next plan
        // uses the warm budget formula, not coldStartOuter.
        final outer = planner.planNext(
          520,
          healthRttMs: 20,
          isFirstBand: false,
        );
        expect(outer, closeTo(356.8248232305542, 1e-6));
      },
    );
  });

  group('BandPlanner.reset', () {
    test(
      'clears every smoothed stat, both server-time regimes included, and the band walk',
      () {
        final planner = BandPlanner();
        planner.record(
          rttMs: 300,
          serverTimeMs: 100,
          payloadBytes: 360000,
          areaFetchedM2: 1800000,
          healthRttMs: 20,
          isFirstBand: true,
        );
        planner.record(
          rttMs: 300,
          serverTimeMs: 80,
          payloadBytes: 360000,
          areaFetchedM2: 1800000,
          healthRttMs: 20,
          isFirstBand: false,
        );
        planner.planNext(520, healthRttMs: 20, isFirstBand: false);

        expect(planner.sweepStats.bands, 2);

        planner.reset();

        expect(planner.throughput.value, isNull);
        expect(planner.density.value, isNull);
        expect(planner.firstBandServerTime.value, isNull);
        expect(planner.laterBandServerTime.value, isNull);
        expect(planner.currentOuter, 0.0);
        expect(planner.sweepStats.bands, 0);
        expect(planner.sweepStats.totalPayloadBytes, 0);
      },
    );
  });

  group('BandPlanner.sweepStats', () {
    test('accumulates band count and totals across record calls', () {
      final planner = BandPlanner();

      // payloadTime = max(1, 300 - 100 - 20) = 180
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 36000,
        areaFetchedM2: 180000,
        healthRttMs: 20,
        isFirstBand: false,
      );
      // payloadTime = max(1, 400 - 150 - 30) = 220
      planner.record(
        rttMs: 400,
        serverTimeMs: 150,
        payloadBytes: 50000,
        areaFetchedM2: 100000,
        healthRttMs: 30,
        isFirstBand: true,
      );

      expect(planner.sweepStats.bands, 2);
      expect(planner.sweepStats.totalRttMs, closeTo(700.0, 1e-9));
      expect(planner.sweepStats.totalServerTimeMs, closeTo(250.0, 1e-9));
      expect(planner.sweepStats.totalHealthRttMs, closeTo(50.0, 1e-9));
      expect(planner.sweepStats.totalPayloadTimeMs, closeTo(400.0, 1e-9));
      expect(planner.sweepStats.totalPayloadBytes, 86000);
    });

    test('summary reports seconds, KB and throughput for known inputs', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 36000,
        areaFetchedM2: 180000,
        healthRttMs: 20,
        isFirstBand: false,
      );
      planner.record(
        rttMs: 400,
        serverTimeMs: 150,
        payloadBytes: 50000,
        areaFetchedM2: 100000,
        healthRttMs: 30,
        isFirstBand: true,
      );

      // totals: rtt 700ms -> 0.700s, server 250ms -> 0.250s, health 50ms ->
      // 0.050s, payload time 400ms -> 0.400s, payload 86000B -> 86.00KB.
      // throughput = totalPayloadBytes / totalRttMs = 86000 / 700 =
      // 122.857142... -> 122.86KB/s.
      final summary = planner.sweepStats.summary;
      expect(summary, contains('2 bands'));
      expect(summary, contains('0.700s'));
      expect(summary, contains('0.250s'));
      expect(summary, contains('0.050s'));
      expect(summary, contains('0.400s'));
      expect(summary, contains('86.00KB'));
      expect(summary, contains('122.86KB/s'));

      // Per-band lines, numbered in recorded order, carry each band's own
      // figures. Band 1: payloadTime = 300 - 100 - 20 = 180ms, throughput =
      // 36000/180 = 200.00KB/s. Band 2: payloadTime = 400 - 150 - 30 =
      // 220ms, throughput = 50000/220 = 227.2727... -> 227.27KB/s.
      expect(summary, contains('band 1:'));
      expect(summary, contains('300.0ms'));
      expect(summary, contains('100.0ms'));
      expect(summary, contains('20.0ms'));
      expect(summary, contains('180.0ms'));
      expect(summary, contains('36.00KB'));
      expect(summary, contains('200.00KB/s'));
      expect(summary, contains('band 2:'));
      expect(summary, contains('400.0ms'));
      expect(summary, contains('150.0ms'));
      expect(summary, contains('30.0ms'));
      expect(summary, contains('220.0ms'));
      expect(summary, contains('50.00KB'));
      expect(summary, contains('227.27KB/s'));
    });

    test('reset empties the per-band entries as well as the totals', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 300,
        serverTimeMs: 100,
        payloadBytes: 36000,
        areaFetchedM2: 180000,
        healthRttMs: 20,
        isFirstBand: false,
      );
      expect(planner.sweepStats.summary, contains('band 1:'));

      planner.sweepStats.reset();

      expect(planner.sweepStats.bands, 0);
      final summary = planner.sweepStats.summary;
      expect(summary, contains('0 bands'));
      expect(summary, isNot(contains('band 1:')));
    });

    test('zero total rtt reports zero throughput without dividing by zero', () {
      final planner = BandPlanner();
      planner.record(
        rttMs: 0,
        serverTimeMs: 0,
        payloadBytes: 500,
        areaFetchedM2: 1000,
        healthRttMs: 0,
        isFirstBand: false,
      );

      expect(planner.sweepStats.totalRttMs, 0.0);
      expect(() => planner.sweepStats.summary, returnsNormally);
      expect(planner.sweepStats.summary, contains('0.00KB/s'));
    });
  });
}
