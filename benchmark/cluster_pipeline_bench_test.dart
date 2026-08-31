/// Pure-Dart pipeline benchmark for the clustering engine
/// (`core/engines/clustering/`) — times each phase over synthetic data so an
/// isolate-migration rewrite has a comparable before/after baseline.
///
/// This runs as a `flutter test` file, not a plain `dart run` script:
/// `near_point_clusterer.dart` imports `core/observability/instrumentation.dart`
/// for its `span` markers, and that file pulls in `flutter/foundation.dart`
/// and `flutter_riverpod` — so the pipeline is not actually Flutter-free once
/// its real import graph is followed, even though every phase function is
/// itself plain Dart over typed arrays.
///
/// Usage:
///   flutter test benchmark/cluster_pipeline_bench_test.dart \
///     --dart-define=BENCH_N=250000 --dart-define=BENCH_LABEL=baseline-main-250k
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

import '../test/support/frame_stats.dart';
import '../test/support/synthetic_near_points.dart';

/// Point count. Injectable via `--dart-define=BENCH_N=<n>` so the same file
/// benchmarks scaling (e.g. 50k vs 250k) without editing source.
const _n = int.fromEnvironment('BENCH_N', defaultValue: 250000);

/// Run label used for both the printed table and the result filename.
/// Defaults to `unlabelled-<n>` when not given.
const _labelDefine = String.fromEnvironment('BENCH_LABEL');

/// Discarded iterations run before measuring, so JIT warm-up/inline caches
/// don't bias the first measured samples.
const _warmupIterations = int.fromEnvironment('BENCH_WARMUP', defaultValue: 2);

/// Measured iterations a phase's median/min are computed from.
const _measuredIterations = int.fromEnvironment('BENCH_ITERS', defaultValue: 5);

const _benchLat = 51.5;
const _benchLng = -0.12;

/// Cluster bins timed by the `nearPointCluster` phase — a spread of zoom
/// levels (see `zoom_radius.dart`'s bin model) rather than one radius, so a
/// regression that only shows up at a particular absorption radius isn't
/// hidden by averaging.
const _benchBins = [15, 17, 19];

void main() {
  test(
    'cluster pipeline phase timings ($_n points)',
    () {
      final label = _labelDefine.isEmpty ? 'unlabelled-$_n' : _labelDefine;
      final points = generateSyntheticNearPoints(
        n: _n,
        centerLat: _benchLat,
        centerLng: _benchLng,
      );

      final phases = <String, _Timed<Object?>>{};
      final clusterCounts = <String, int>{};

      final indexTiming = _time(
        () => buildClusterIndex(points, _benchLat, _benchLng),
      );
      phases['buildClusterIndex'] = indexTiming;
      final index = indexTiming.value;

      final scoreOrderTiming = _time(
        () => buildRankOrder(points, ClusterSort.score),
      );
      phases['buildRankOrder.score'] = scoreOrderTiming;
      final scoreOrder = scoreOrderTiming.value;

      phases['buildRankOrder.recency'] = _time(
        () => buildRankOrder(points, ClusterSort.recency),
      );

      for (final bin in _benchBins) {
        final radius = absorptionRadiusForBin(bin);
        final timing = _time(
          () => nearPointCluster(
            points: points,
            index: index,
            rankOrder: scoreOrder,
            radiusMetres: radius,
          ),
        );
        phases['nearPointCluster.bin$bin'] = timing;
        clusterCounts['nearPointCluster.bin$bin'] = timing.value.length;
      }

      // bin 17 stands in for a settled browsing view — the same zoom the
      // perf-test warm-up and screenshot poses converge on.
      final wholeTiming = _time(
        () => clusterPoints(
          points: points,
          centerLat: _benchLat,
          centerLng: _benchLng,
          radiusMetres: absorptionRadiusForBin(17),
          sort: ClusterSort.score,
        ),
      );
      phases['clusterPoints.bin17'] = wholeTiming;
      clusterCounts['clusterPoints.bin17'] = wholeTiming.value.length;

      _printTable(label: label, n: _n, phases: phases);
      _writeResultJson(
        label: label,
        n: _n,
        phases: phases,
        clusterCounts: clusterCounts,
      );
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}

/// One timed phase: the warm-up-then-measure sample set plus the last
/// measured call's return value, so a caller can both report timings and
/// keep using the phase's output (e.g. the index a later phase reuses)
/// without rebuilding it outside the timing loop.
class _Timed<T> {
  _Timed(this.value, this.samplesMs);

  final T value;
  final List<double> samplesMs;

  double get medianMs => percentile(samplesMs, 50);
  double get minMs => samplesMs.reduce((a, b) => a < b ? a : b);
}

_Timed<T> _time<T>(T Function() fn) {
  for (var i = 0; i < _warmupIterations; i++) {
    fn();
  }
  final samples = <double>[];
  late T last;
  for (var i = 0; i < _measuredIterations; i++) {
    final stopwatch = Stopwatch()..start();
    last = fn();
    stopwatch.stop();
    samples.add(stopwatch.elapsedMicroseconds / 1000);
  }
  return _Timed(last, samples);
}

void _printTable({
  required String label,
  required int n,
  required Map<String, _Timed<Object?>> phases,
}) {
  final buffer = StringBuffer()
    ..writeln()
    ..writeln('=== cluster pipeline benchmark: $label (n=$n) ===')
    ..writeln(
      '${'phase'.padRight(24)}${'median ms'.padLeft(12)}${'min ms'.padLeft(12)}',
    );
  for (final entry in phases.entries) {
    buffer.writeln(
      '${entry.key.padRight(24)}'
      '${entry.value.medianMs.toStringAsFixed(2).padLeft(12)}'
      '${entry.value.minMs.toStringAsFixed(2).padLeft(12)}',
    );
  }
  // ignore: avoid_print
  print(buffer.toString());
}

void _writeResultJson({
  required String label,
  required int n,
  required Map<String, _Timed<Object?>> phases,
  required Map<String, int> clusterCounts,
}) {
  final json = {
    'label': label,
    'n': n,
    'generatedAtUtc': DateTime.now().toUtc().toIso8601String(),
    'warmupIterations': _warmupIterations,
    'measuredIterations': _measuredIterations,
    'phases': {
      for (final entry in phases.entries)
        entry.key: {
          'medianMs': entry.value.medianMs,
          'minMs': entry.value.minMs,
          'samplesMs': entry.value.samplesMs,
        },
    },
    'clusterCounts': clusterCounts,
  };

  final dir = Directory('benchmark/results');
  dir.createSync(recursive: true);
  final file = File('${dir.path}/$label.json');
  file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(json));
  // ignore: avoid_print
  print('wrote ${file.path}');
}
