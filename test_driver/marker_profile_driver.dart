/// Host side of the marker-load profiling run: takes the JSONL the device
/// hands back over `integration_test`'s response-data channel and writes it
/// into the logviewer's own logs directory, confirming the bytes are on disk
/// before returning — the driver tears the app down the moment this returns,
/// and an unconfirmed write races that teardown.
///
/// Alongside the JSONL, the device also hands back the engine's own
/// `PATINA_PERF` log spanning the same run (`integration_test/
/// marker_profile_test.dart` turns it on/off around the run and reads the
/// device-local file back into `enginePerfLog`) — written here next to the
/// JSONL as `<same-basename>.engine.log`, so the pair is obvious in a
/// directory listing.
///
/// The two files are not merged, and reading them side by side needs a
/// clock note: the JSONL's `t` is milliseconds on a Dart `Stopwatch` zeroed
/// at `markerProfiler.startRun()`; the engine log carries no timestamps at
/// all, only per-call durations (`dur_us=`/`interval_us=`) on Rust's
/// `Instant`, a different clock with no shared epoch. A reader reconstructs
/// the engine log's own elapsed-time axis by summing `interval_us` from its
/// first line forward, then lines the two axes up at their run start —
/// `setPerfLogging(true)` and `markerProfiler.startRun()` are back-to-back
/// synchronous calls on the same isolate, so their origins are within a
/// frame or two of each other, not exact. Good enough to find the same
/// stall in both files; not good enough to join them programmatically.
///
/// Drive with:
/// ```
/// flutter drive \
///   --driver=test_driver/marker_profile_driver.dart \
///   --target=integration_test/marker_profile_test.dart \
///   -d <device-id> --profile \
///   --dart-define=MARKER_PROFILE=true \
///   --dart-define=RUN_LABEL=baseline \
///   --dart-define=MOVES=all \
///   --dart-define=SPEED=1 \
///   --dart-define=RUN_DEVICE="iPhone 16 sim" \
///   --dart-define=RUN_FRONTEND_SHA=$(git rev-parse --short HEAD) \
///   --dart-define=RUN_FRONTEND_DIRTY=$(git diff --quiet && echo false || echo true) \
///   --dart-define=RUN_MAP_PATINA_SHA=$(git -C ../map-patina rev-parse --short HEAD) \
///   --dart-define=RUN_MAP_PATINA_DIRTY=$(git -C ../map-patina diff --quiet && echo false || echo true)
/// ```
/// One movement: `--dart-define=MOVES=rotations`. Four times faster:
/// `--dart-define=SPEED=4`. Static hold on its own:
/// `--dart-define=MOVES=static_hold`.
///
/// `LOGVIEWER_LOGS_DIR` overrides where runs land; the default is the
/// logviewer checkout beside this repo.
library;

import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

/// Where run files land when `LOGVIEWER_LOGS_DIR` says nothing. Relative to
/// this repo's root, which is `flutter drive`'s own working directory.
const _kDefaultLogsDir = '../logviewer/logs';

Future<void> main() async {
  await integrationDriver(
    responseDataCallback: (data) async {
      final jsonl = data?['markerProfileJsonl'] as String?;
      if (jsonl == null) {
        await writeResponseData(data);
        return;
      }
      final name =
          (data?['markerProfileFilename'] as String?) ?? 'marker-profile.jsonl';
      final dir =
          Platform.environment['LOGVIEWER_LOGS_DIR'] ?? _kDefaultLogsDir;
      final file = File('$dir/$name');
      final bytes = utf8.encode(jsonl);
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes, flush: true);

      // Read the length back off disk rather than trusting the write: this
      // is the one moment the payload exists in two places, and the next
      // thing to happen is the app being torn down.
      final written = file.existsSync() ? file.lengthSync() : -1;
      if (written != bytes.length) {
        throw StateError(
          'marker profile write not confirmed: ${file.path} '
          'holds $written of ${bytes.length} bytes',
        );
      }
      stdout.writeln(
        '[MARKER_PROFILE] wrote ${file.absolute.path} ($written bytes)',
      );

      // Companion engine log, named off the JSONL's own basename so the two
      // pair up in a directory listing -- see this file's doc header. Only
      // written when the device actually sent one: an older test target, or
      // a run where the engine perf sink failed to open, still produces the
      // JSONL alone rather than losing the whole response.
      final enginePerfLog = data?['enginePerfLog'] as String?;
      if (enginePerfLog != null && enginePerfLog.isNotEmpty) {
        final engineName = name.replaceAll(RegExp(r'\.jsonl$'), '.engine.log');
        final engineFile = File('$dir/$engineName');
        final engineBytes = utf8.encode(enginePerfLog);
        engineFile.writeAsBytesSync(engineBytes, flush: true);
        final engineWritten = engineFile.existsSync()
            ? engineFile.lengthSync()
            : -1;
        if (engineWritten != engineBytes.length) {
          throw StateError(
            'engine perf log write not confirmed: ${engineFile.path} '
            'holds $engineWritten of ${engineBytes.length} bytes',
          );
        }
        stdout.writeln(
          '[MARKER_PROFILE] wrote ${engineFile.absolute.path} '
          '($engineWritten bytes)',
        );
      }

      // Everything else on the channel keeps its usual home, so a run that
      // also carried screenshots or perf results loses neither.
      final rest = {...?data}
        ..remove('markerProfileJsonl')
        ..remove('markerProfileFilename')
        ..remove('enginePerfLog');
      if (rest.isNotEmpty) await writeResponseData(rest);
    },
  );
}
