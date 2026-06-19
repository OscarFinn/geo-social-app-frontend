import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

// ── Flag ──────────────────────────────────────────────────────────────────────

/// Enable via `--dart-define=PROFILING=true`. Dead-code eliminated when off.
const kProfiling = bool.fromEnvironment('PROFILING');

// ── Span helper ───────────────────────────────────────────────────────────────

/// Wraps [fn] in a DevTools Performance timeline span named [name].
/// No-op (zero overhead) when [kProfiling] is false.
T span<T>(String name, T Function() fn) {
  if (!kProfiling) return fn();
  return Timeline.timeSync(name, fn);
}

// ── Provider fire counter ─────────────────────────────────────────────────────

/// Counts [didUpdateProvider] calls per provider name and flushes a tally
/// via [debugPrint] on demand or via a periodic timer started with [startTimer].
///
/// Enabled by default when [kProfiling] is true. Pass `enabled: true` in
/// tests to exercise the counting without the compile-time flag.
base class ProfilingObserver extends ProviderObserver {
  ProfilingObserver({bool enabled = kProfiling}) : _enabled = enabled;

  final bool _enabled;
  final _counts = <String, int>{};
  Timer? _timer;

  /// Read-only snapshot of current accumulated counts.
  Map<String, int> get counts => Map.unmodifiable(_counts);

  /// Start the periodic flush timer. No-op when [_enabled] is false.
  void startTimer({Duration interval = const Duration(seconds: 10)}) {
    if (!_enabled) return;
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => flush());
  }

  void stopTimer() => _timer?.cancel();

  /// Print the current tally and reset counts.
  void flush() {
    if (_counts.isEmpty) return;
    if (_enabled) {
      final sorted = _counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final lines = sorted.map((e) => '  ${e.key}: ${e.value}').join('\n');
      debugPrint('[PROFILING] provider fires:\n$lines');
    }
    _counts.clear();
  }

  @override
  void didUpdateProvider(
    ProviderObserverContext context,
    Object? previousValue,
    Object? newValue,
  ) {
    if (!_enabled) return;
    final name = context.provider.name ?? context.provider.runtimeType.toString();
    _counts[name] = (_counts[name] ?? 0) + 1;
  }
}

/// Singleton registered on [ProviderScope]. No-op when [kProfiling] is false.
final profilingObserver = ProfilingObserver();
