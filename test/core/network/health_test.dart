import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/network/health.dart';

typedef _Probe = Future<({int? statusCode, double? rttMs})> Function();

_Probe _fixedProbe(double rttMs, {required void Function() onCall}) =>
    () async {
      onCall();
      return (statusCode: 200, rttMs: rttMs);
    };

_Probe _sequenceProbe(List<double> rtts, {required void Function() onCall}) {
  var i = 0;
  return () async {
    onCall();
    return (statusCode: 200, rttMs: rtts[i++]);
  };
}

_Probe _failingProbe({required void Function() onCall}) => () async {
  onCall();
  throw Exception('probe failed');
};

void main() {
  group('NetworkHealthNotifier.ensureFresh', () {
    test('a fresh cached value within maxAge is returned without probing', () async {
      var probeCalls = 0;
      final container = ProviderContainer(
        overrides: [
          healthProbeProvider.overrideWithValue(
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
    });

    test('a stale/absent value fires exactly 3 probes and stores the min', () async {
      var probeCalls = 0;
      final container = ProviderContainer(
        overrides: [
          healthProbeProvider.overrideWithValue(
            _sequenceProbe([30.0, 10.0, 20.0], onCall: () => probeCalls++),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(networkHealthProvider.notifier);
      final result = await notifier.ensureFresh();

      expect(probeCalls, 3);
      expect(result, 10.0);
      expect(container.read(networkHealthProvider).rttMs, 10.0);
    });

    test('Duration.zero maxAge always treats a cached value as stale', () async {
      var probeCalls = 0;
      final container = ProviderContainer(
        overrides: [
          healthProbeProvider.overrideWithValue(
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
    });

    test('concurrent calls share one burst', () async {
      var probeCalls = 0;
      final container = ProviderContainer(
        overrides: [
          healthProbeProvider.overrideWithValue(() async {
            probeCalls++;
            await Future<void>.delayed(Duration.zero);
            return (statusCode: 200, rttMs: 10.0);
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

    test('a burst failure with a cached value returns the stale value', () async {
      final container = ProviderContainer(
        overrides: [
          healthProbeProvider.overrideWithValue(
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
    });

    test('a burst failure with no cached value rethrows', () async {
      final container = ProviderContainer(
        overrides: [
          healthProbeProvider.overrideWithValue(
            _failingProbe(onCall: () {}),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(networkHealthProvider.notifier);

      expect(() => notifier.ensureFresh(), throwsException);
    });
  });
}
