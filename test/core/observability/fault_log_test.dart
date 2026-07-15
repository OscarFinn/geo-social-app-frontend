import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/fault.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import 'package:geo_social/core/observability/fault_sink.dart';

class _RecordingSink implements FaultSink {
  final received = <Fault>[];

  @override
  void receive(Fault fault) => received.add(fault);
}

class _ThrowingSink implements FaultSink {
  @override
  void receive(Fault fault) => throw StateError('sink exploded');
}

void main() {
  group('FaultLog', () {
    test('report fans out to every sink', () {
      final a = _RecordingSink();
      final b = _RecordingSink();
      final log = FaultLog(sinks: [a, b]);

      log.report(StateError('boom'), StackTrace.current);

      expect(a.received, hasLength(1));
      expect(b.received, hasLength(1));
    });

    test('a throwing sink does not propagate and does not block others', () {
      final before = _RecordingSink();
      final throwing = _ThrowingSink();
      final after = _RecordingSink();
      final log = FaultLog(sinks: [before, throwing, after]);

      expect(
        () => log.report(StateError('boom'), StackTrace.current),
        returnsNormally,
      );
      expect(before.received, hasLength(1));
      expect(after.received, hasLength(1));
    });

    test('the current breadcrumb trail is attached to a reported fault', () {
      final sink = _RecordingSink();
      final log = FaultLog(sinks: [sink]);

      log.crumb('screen', 'opened map');
      log.crumb('network', 'sweep started');
      log.report(StateError('boom'), StackTrace.current);

      final trail = sink.received.single.trail;
      expect(trail, hasLength(2));
      expect(trail[0].category, 'screen');
      expect(trail[0].message, 'opened map');
      expect(trail[1].category, 'network');
      expect(trail[1].message, 'sweep started');
    });

    test('the breadcrumb ring evicts the oldest entry past its cap', () {
      final log = FaultLog(breadcrumbCap: 3);

      log.crumb('a', '1');
      log.crumb('a', '2');
      log.crumb('a', '3');
      log.crumb('a', '4');

      expect(log.trail, hasLength(3));
      expect(log.trail.map((b) => b.message), ['2', '3', '4']);
    });

    test('report carries the error, stack, context tag and fatal flag', () {
      final sink = _RecordingSink();
      final log = FaultLog(sinks: [sink]);
      final error = StateError('boom');
      final stack = StackTrace.current;

      log.report(error, stack, context: 'mapSweep', fatal: true);

      final fault = sink.received.single;
      expect(fault.error, error);
      expect(fault.stack, stack);
      expect(fault.context, 'mapSweep');
      expect(fault.fatal, isTrue);
    });

    test('fatal defaults to false and context defaults to null', () {
      final sink = _RecordingSink();
      final log = FaultLog(sinks: [sink]);

      log.report(StateError('boom'), StackTrace.current);

      final fault = sink.received.single;
      expect(fault.fatal, isFalse);
      expect(fault.context, isNull);
    });
  });
}
