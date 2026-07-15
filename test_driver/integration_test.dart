import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

/// Host-side driver: each `takeScreenshot(name)` call's engine bytes are
/// written straight to `screenshots/<name>.png` (name already carries
/// `RUNDIR/pose`, or `RUNDIR/zwarm_pose` for the throwaway warm-up shots).
///
/// This used to ignore the engine bytes and shell out to
/// `xcrun simctl io booted screenshot` instead, because the platform-view
/// (native map) capture lags one composited frame and a native grab was the
/// only way to see the right pose. But `onScreenshot` only fires once, in a
/// batch, after the whole test finishes — so a native grab could only ever
/// capture whatever pose the app happened to end on, forcing one pose per
/// run. The all-poses test now works around the lag itself with a double
/// capture per pose (see `integration_test/screenshot_spike_test.dart`), so
/// the engine bytes are the real payload again and the native grab is gone.
/// The single-pose fallback mode no longer gets a native-quality grab here;
/// compare against the earlier simctl-captured baselines in git history if
/// that mode is needed again.
Future<void> main() async {
  await integrationDriver(
    onScreenshot: (
      String name,
      List<int> bytes, [
      Map<String, Object?>? args,
    ]) async {
      final file = File('screenshots/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
      return true;
    },
  );
}
