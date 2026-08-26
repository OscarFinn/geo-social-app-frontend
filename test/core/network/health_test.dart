import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/network/health.dart';

typedef _Probe =
    Future<({int? statusCode, double? rttMs, String? dbKind})> Function();

_Probe _fixedProbe(
  double rttMs, {
  required void Function() onCall,
  String? dbKind,
}) => () async {
  onCall();
  return (statusCode: 200, rttMs: rttMs, dbKind: dbKind);
};

_Probe _sequenceProbe(
  List<double> rtts, {
  required void Function() onCall,
  List<String?>? dbKinds,
}) {
  var i = 0;
  return () async {
    onCall();
    final idx = i++;
    return (
      statusCode: 200,
      rttMs: rtts[idx],
      dbKind: dbKinds == null ? null : dbKinds[idx],
    );
  };
}

_Probe _failingProbe({required void Function() onCall}) => () async {
  onCall();
  throw Exception('probe failed');
};

void main() {
  group('NetworkHealthNotifier.ensureFresh', () {
    test(
      'a fresh cached value within maxAge is returned without probing',
      () async {
        var probeCalls = 0;
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              _fixedProbe(10.0, onCall: () => probeCalls++),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        notifier.state = NetworkHealth(rttMs: 42.0, measuredAt: DateTime.now());

        final result = await notifier.ensureFresh(
          maxAge: const Duration(seconds: 60),
        );

        expect(result, 42.0);
        expect(probeCalls, 0);
      },
    );

    test(
      'a stale/absent value with samples confirmed by the floor fires exactly 3 probes and stores the min',
      () async {
        var probeCalls = 0;
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              // Probe 2 (19.0) confirms probe 1 (20.0) within tolerance, but
              // the floor of 3 still forces a 3rd probe; probe 3 (20.5) also
              // confirms, so the burst stops at 3 — with the min (19.0, the
              // middle sample) stored, not the last probe's value.
              _sequenceProbe([20.0, 19.0, 20.5], onCall: () => probeCalls++),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        final result = await notifier.ensureFresh();

        expect(probeCalls, 3);
        expect(result, 19.0);
        expect(container.read(networkHealthProvider).rttMs, 19.0);
      },
    );

    test(
      'stable samples confirm immediately after the floor: exactly 3 probes, min stored',
      () async {
        var probeCalls = 0;
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              _sequenceProbe([100.0, 101.0, 102.0], onCall: () => probeCalls++),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        final result = await notifier.ensureFresh();

        expect(probeCalls, 3);
        expect(result, 100.0);
      },
    );

    test(
      'a warm-up ladder that settles late runs a 4th probe that both confirms and improves the min',
      () async {
        var probeCalls = 0;
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              _sequenceProbe([
                1000.0,
                400.0,
                120.0,
                118.0,
              ], onCall: () => probeCalls++),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        final result = await notifier.ensureFresh();

        expect(probeCalls, 4);
        expect(result, 118.0);
      },
    );

    test(
      'a big improvement over the min does not confirm the burst, so a 4th probe fires',
      () async {
        var probeCalls = 0;
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              // 400 and 120 are both >25% off the running min that preceded
              // them, so neither confirms; only the repeated 120 on probe 4
              // reproduces the min and stops the burst.
              _sequenceProbe([
                1000.0,
                400.0,
                120.0,
                120.0,
              ], onCall: () => probeCalls++),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        final result = await notifier.ensureFresh();

        expect(probeCalls, 4);
        expect(result, 120.0);
      },
    );

    test(
      'samples that keep improving beyond tolerance never confirm, so the burst runs to the cap of 8 and stores the overall min',
      () async {
        var probeCalls = 0;
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              // Each sample is 30% below the previous one — always a bigger
              // improvement than the 25% confirmation tolerance allows.
              _sequenceProbe([
                1000.0,
                700.0,
                490.0,
                343.0,
                240.1,
                168.07,
                117.649,
                82.3543,
              ], onCall: () => probeCalls++),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        final result = await notifier.ensureFresh();

        expect(probeCalls, 8);
        expect(result, 82.3543);
      },
    );

    test(
      'Duration.zero maxAge always treats a cached value as stale',
      () async {
        var probeCalls = 0;
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              _fixedProbe(15.0, onCall: () => probeCalls++),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        notifier.state = NetworkHealth(rttMs: 99.0, measuredAt: DateTime.now());

        final result = await notifier.ensureFresh(maxAge: Duration.zero);

        expect(probeCalls, 3);
        expect(result, 15.0);
      },
    );

    test('concurrent calls share one burst', () async {
      var probeCalls = 0;
      final container = ProviderContainer(
        overrides: [
          networkHealthProbeProvider.overrideWithValue(() async {
            probeCalls++;
            await Future<void>.delayed(Duration.zero);
            return (statusCode: 200, rttMs: 10.0, dbKind: null);
          }),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(networkHealthProvider.notifier);
      final first = notifier.ensureFresh();
      final second = notifier.ensureFresh();

      final results = await Future.wait([first, second]);

      expect(probeCalls, 3);
      expect(results, [10.0, 10.0]);
    });

    test(
      'a burst failure with a cached value returns the stale value',
      () async {
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              _failingProbe(onCall: () {}),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        notifier.state = NetworkHealth(
          rttMs: 42.0,
          measuredAt: DateTime.now().subtract(const Duration(minutes: 5)),
        );

        final result = await notifier.ensureFresh();

        expect(result, 42.0);
      },
    );

    test('a burst failure with no cached value rethrows', () async {
      final container = ProviderContainer(
        overrides: [
          networkHealthProbeProvider.overrideWithValue(
            _failingProbe(onCall: () {}),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(networkHealthProvider.notifier);

      expect(() => notifier.ensureFresh(), throwsException);
    });

    test(
      'the first non-null dbKind seen in a burst is stored on the resulting state',
      () async {
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              _sequenceProbe(
                [100.0, 101.0, 102.0],
                onCall: () {},
                dbKinds: [null, kDbKindDev, kDbKindDev],
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        await notifier.ensureFresh();

        expect(container.read(networkHealthProvider).dbKind, kDbKindDev);
      },
    );

    test(
      'a later burst that sees no dbKind sample keeps the previously stored kind',
      () async {
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              _fixedProbe(15.0, onCall: () {}),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        notifier.state = NetworkHealth(
          rttMs: 99.0,
          measuredAt: DateTime.now(),
          dbKind: kDbKindProd,
        );

        await notifier.ensureFresh(maxAge: Duration.zero);

        expect(container.read(networkHealthProvider).dbKind, kDbKindProd);
      },
    );

    test(
      'a burst failure leaves a previously stored dbKind untouched',
      () async {
        final container = ProviderContainer(
          overrides: [
            networkHealthProbeProvider.overrideWithValue(
              _failingProbe(onCall: () {}),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(networkHealthProvider.notifier);
        notifier.state = NetworkHealth(
          rttMs: 42.0,
          measuredAt: DateTime.now().subtract(const Duration(minutes: 5)),
          dbKind: kDbKindDev,
        );

        await notifier.ensureFresh();

        expect(container.read(networkHealthProvider).dbKind, kDbKindDev);
      },
    );
  });

  group('parseDbKind', () {
    test('a body with the prod kind parses to kDbKindProd', () {
      expect(parseDbKind({'db': kDbKindProd}), kDbKindProd);
    });

    test('a body with the dev kind parses to kDbKindDev', () {
      expect(parseDbKind({'db': kDbKindDev}), kDbKindDev);
    });

    test('a null body (old backend / empty response) parses to null', () {
      expect(parseDbKind(null), isNull);
    });

    test('a non-JSON string body parses to null', () {
      expect(parseDbKind('not json'), isNull);
    });

    test('a body missing the db key parses to null', () {
      expect(parseDbKind({'other': 'field'}), isNull);
    });

    test('a body with an unrecognised db value parses to null', () {
      expect(parseDbKind({'db': 'staging'}), isNull);
    });
  });
}
