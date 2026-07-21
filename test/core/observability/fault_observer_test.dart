import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/fault.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import 'package:geo_social/core/observability/fault_observer.dart';
import 'package:geo_social/core/observability/fault_sink.dart';

class _RecordingSink implements FaultSink {
  final received = <Fault>[];

  @override
  void receive(Fault fault) => received.add(fault);
}

void main() {
  group('FaultObserver', () {
    test(
      'a provider that throws produces a fault on the injected FaultLog',
      () {
        final sink = _RecordingSink();
        final log = FaultLog(sinks: [sink]);
        final observer = FaultObserver(log: log);

        final broken = Provider<int>(
          (ref) => throw StateError('build failed'),
          name: 'broken',
        );
        final container = ProviderContainer(observers: [observer]);
        addTearDown(container.dispose);

        expect(() => container.read(broken), throwsA(anything));
        expect(sink.received, hasLength(1));
        expect(sink.received.single.error, isA<StateError>());
        expect(sink.received.single.context, 'broken');
      },
    );

    test('defaults to the singleton FaultLog when none is injected', () {
      final observer = FaultObserver();
      expect(observer.log, faultLog);
    });
  });
}
