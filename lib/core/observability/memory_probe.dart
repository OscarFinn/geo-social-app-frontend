import 'dart:io';

/// One [MemoryProbe.delta] measurement: the RSS reading immediately before
/// and immediately after the wrapped job ran.
class MemoryDelta {
  const MemoryDelta({
    required this.name,
    required this.beforeBytes,
    required this.afterBytes,
  });

  final String name;
  final int beforeBytes;
  final int afterBytes;

  /// Positive when RSS grew over the job, negative when it shrank.
  int get deltaBytes => afterBytes - beforeBytes;
}

/// A point-in-time read handed back by [MemoryProbe.snapshot]: current RSS,
/// every registered gauge's live value, and the recorded delta history.
class MemorySnapshot {
  const MemorySnapshot({
    required this.rssBytes,
    required this.gauges,
    required this.deltas,
  });

  final int rssBytes;
  final Map<String, int> gauges;
  final List<MemoryDelta> deltas;
}

/// RSS instrumentation facility: before/after deltas around a job, named
/// live gauges (e.g. a cache reporting its byte total), and point-in-time
/// snapshots. General-purpose — not tied to any one caller.
class MemoryProbe {
  // Takes the public name `rssBytes` at call sites (Dart requires that for
  // named params even when assigned to a private field) but stores it
  // privately so it can't be reassigned after construction.
  MemoryProbe({int Function() rssBytes = _defaultRssBytes})
    : _rssBytes = rssBytes; // ignore: prefer_initializing_formals

  static int _defaultRssBytes() => ProcessInfo.currentRss;

  static const _maxDeltas = 64;

  final int Function() _rssBytes;
  final _deltas = <MemoryDelta>[];
  final _gauges = <String, int Function()>{};

  /// Recorded deltas, oldest first, bounded to the most recent 64.
  List<MemoryDelta> get deltas => List.unmodifiable(_deltas);

  /// Runs [job], recording RSS immediately before it starts and immediately
  /// after it settles. Returns the job's result unchanged.
  Future<T> delta<T>(String name, Future<T> Function() job) async {
    final before = _rssBytes();
    final result = await job();
    _recordDelta(name, before, _rssBytes());
    return result;
  }

  /// Synchronous counterpart to [delta], for a job that must stay
  /// synchronous (e.g. a Riverpod `Notifier.build`, which can't `await`).
  /// Shares the same bounded history.
  T deltaSync<T>(String name, T Function() job) {
    final before = _rssBytes();
    final result = job();
    _recordDelta(name, before, _rssBytes());
    return result;
  }

  void _recordDelta(String name, int before, int after) {
    _deltas.add(
      MemoryDelta(name: name, beforeBytes: before, afterBytes: after),
    );
    if (_deltas.length > _maxDeltas) _deltas.removeAt(0);
  }

  /// Registers a named live gauge (e.g. a cache reporting its byte total),
  /// replacing any existing gauge under [name].
  void registerGauge(String name, int Function() bytes) =>
      _gauges[name] = bytes;

  void unregisterGauge(String name) => _gauges.remove(name);

  /// Current RSS, every gauge's value read live, and the recorded delta
  /// history.
  MemorySnapshot snapshot() => MemorySnapshot(
    rssBytes: _rssBytes(),
    gauges: {for (final entry in _gauges.entries) entry.key: entry.value()},
    deltas: deltas,
  );

  /// Single-line-per-entry text with every byte value in KB — rss, then
  /// each gauge, then each delta's before/after/delta — for a caller to
  /// hand to `debugPrint`. This method itself never prints.
  String describe(MemorySnapshot snapshot) {
    final lines = <String>['rss=${_kb(snapshot.rssBytes)}KB'];
    for (final entry in snapshot.gauges.entries) {
      lines.add('gauge:${entry.key}=${_kb(entry.value)}KB');
    }
    for (final delta in snapshot.deltas) {
      lines.add(
        'delta:${delta.name} before=${_kb(delta.beforeBytes)}KB '
        'after=${_kb(delta.afterBytes)}KB delta=${_kb(delta.deltaBytes)}KB',
      );
    }
    return lines.join('\n');
  }

  int _kb(int bytes) => bytes ~/ 1024;
}
