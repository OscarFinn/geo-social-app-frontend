import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/observability/instrumentation.dart';

// Minimal writable notifier used only to trigger provider updates.
class _Counter extends Notifier<int> {
  @override
  int build() => 0;
  void increment() => state++;
}

void main() {
  group('spanAsync', () {
    test('returns the wrapped future\'s value', () async {
      final result = await spanAsync('test.span', () async => 42);

      expect(result, 42);
    });

    test('rethrows the wrapped future\'s error', () async {
      expect(
        () => spanAsync('test.span', () async => throw StateError('boom')),
        throwsStateError,
      );
    });
  });

  group('ProfilingObserver', () {
    test('counts provider updates by name', () {
      final observer = ProfilingObserver(enabled: true);
      final counter = NotifierProvider<_Counter, int>(
        _Counter.new,
        name: 'counter',
      );
      final container = ProviderContainer(observers: [observer]);
      addTearDown(container.dispose);

      container.read(counter.notifier).increment();
      container.read(counter.notifier).increment();

      expect(observer.counts['counter'], 2);
    });

    test('accumulates counts from multiple providers separately', () {
      final observer = ProfilingObserver(enabled: true);
      final a = NotifierProvider<_Counter, int>(_Counter.new, name: 'a');
      final b = NotifierProvider<_Counter, int>(_Counter.new, name: 'b');
      final container = ProviderContainer(observers: [observer]);
      addTearDown(container.dispose);

      container.read(a.notifier).increment();
      container.read(a.notifier).increment();
      container.read(b.notifier).increment();

      expect(observer.counts['a'], 2);
      expect(observer.counts['b'], 1);
    });

    test('flush resets counts', () {
      final observer = ProfilingObserver(enabled: true);
      final counter = NotifierProvider<_Counter, int>(
        _Counter.new,
        name: 'counter',
      );
      final container = ProviderContainer(observers: [observer]);
      addTearDown(container.dispose);

      container.read(counter.notifier).increment();
      expect(observer.counts['counter'], 1);

      observer.flush();
      expect(observer.counts, isEmpty);
    });

    test('is a no-op when disabled', () {
      final observer = ProfilingObserver(enabled: false);
      final counter = NotifierProvider<_Counter, int>(
        _Counter.new,
        name: 'counter',
      );
      final container = ProviderContainer(observers: [observer]);
      addTearDown(container.dispose);

      container.read(counter.notifier).increment();
      expect(observer.counts, isEmpty);
    });
  });
}
