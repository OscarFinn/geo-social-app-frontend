import 'package:flutter_test/flutter_test.dart';

import 'frame_stats.dart';

void main() {
  group('percentile', () {
    test('p50 of an odd-length list is the middle element', () {
      expect(percentile([5, 1, 3, 2, 4], 50), 3);
    });

    test('p50 of an even-length list interpolates between the two middles', () {
      expect(percentile([1, 2, 3, 4], 50), closeTo(2.5, 1e-9));
    });

    test('p0 is the minimum and p100 is the maximum', () {
      final values = [7.0, 2.0, 9.0, 4.0];
      expect(percentile(values, 0), 2);
      expect(percentile(values, 100), 9);
    });

    test('a single-element list returns that element for any percentile', () {
      expect(percentile([42.0], 0), 42);
      expect(percentile([42.0], 50), 42);
      expect(percentile([42.0], 99), 42);
    });

    test('does not mutate the input list', () {
      final values = [5.0, 1.0, 3.0];
      percentile(values, 50);
      expect(values, [5.0, 1.0, 3.0]);
    });

    test('throws for an empty list', () {
      expect(() => percentile([], 50), throwsArgumentError);
    });

    test('throws for a percentile outside [0, 100]', () {
      expect(() => percentile([1.0], -1), throwsArgumentError);
      expect(() => percentile([1.0], 101), throwsArgumentError);
    });
  });

  group('summarizeMs', () {
    test('reports p50/p90/p99/max together', () {
      final values = List<double>.generate(100, (i) => (i + 1).toDouble());
      final summary = summarizeMs(values);
      expect(summary.p50, closeTo(percentile(values, 50), 1e-9));
      expect(summary.p90, closeTo(percentile(values, 90), 1e-9));
      expect(summary.p99, closeTo(percentile(values, 99), 1e-9));
      expect(summary.max, 100);
    });
  });

  group('missedFrameEstimate', () {
    test('one second at 60Hz expects 60 frames; shortfall is missed', () {
      final r = missedFrameEstimate(windowMs: 1000, frameCount: 55);
      expect(r.expectedFrames, closeTo(60, 1e-9));
      expect(r.missedFrames, 5);
    });

    test('producing at least the expected count means zero missed', () {
      final r = missedFrameEstimate(windowMs: 1000, frameCount: 60);
      expect(r.missedFrames, 0);
      final over = missedFrameEstimate(windowMs: 1000, frameCount: 70);
      expect(over.missedFrames, 0);
    });

    test('expected count rounds to the nearest frame before differencing', () {
      // 505ms at 60Hz = 30.3 expected -> rounds to 30.
      final r = missedFrameEstimate(windowMs: 505, frameCount: 28);
      expect(r.missedFrames, 2);
    });

    test('refresh rate is injectable', () {
      final r = missedFrameEstimate(
        windowMs: 1000,
        frameCount: 100,
        refreshHz: 120,
      );
      expect(r.expectedFrames, closeTo(120, 1e-9));
      expect(r.missedFrames, 20);
    });

    test('an empty window expects and misses nothing', () {
      final r = missedFrameEstimate(windowMs: 0, frameCount: 0);
      expect(r.expectedFrames, 0);
      expect(r.missedFrames, 0);
    });
  });

  group('jankCounts', () {
    test('counts frames strictly over 16ms and 32ms, not at the boundary', () {
      final result = jankCounts([10, 16, 16.1, 32, 32.1]);
      expect(result.over16ms, 3); // 16.1, 32, 32.1
      expect(result.over32ms, 1); // 32.1 only
    });

    test('an empty list has zero jank', () {
      final result = jankCounts(const []);
      expect(result.over16ms, 0);
      expect(result.over32ms, 0);
    });
  });
}
