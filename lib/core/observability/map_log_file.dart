/// File channel for one map session's merged operational timeline: settle
/// profiling, camera-drill events, and the map engine's own diagnostics
/// together -- the counterpart to `FileFaultSink` (`fault_sink.dart`). Every
/// line is one JSON object carrying a `type` field (`settle`, `camera`, or
/// `engine`) so a reader can filter the merged stream back apart.
library;

import 'dart:convert';
import 'dart:io';

import 'settle_profile.dart';

/// Appends one JSON object per line to [file] as each source (settle close,
/// camera event, engine event) feeds it, so a kill mid-session loses nothing
/// already written. On construction, deletes older `map-*.jsonl` siblings of
/// [file] beyond the newest [keepRuns] -- nothing is evicted within a run,
/// unlike `FileFaultSink`: a session wants its whole history, and a long
/// session is single-digit MB.
class MapLogFile {
  MapLogFile(this.file, {this.keepRuns = 4}) {
    _pruneOlderRuns();
  }

  final File file;
  final int keepRuns;

  /// Log line prefix the once-per-run `file=<path>` debugPrint uses --
  /// mirrors `SettleProfiler.logPrefix`/`DrillProfiler.logPrefix`.
  static const logPrefix = '[MAP_LOG]';

  void receiveSettle(SettleRecord record) =>
      _append({'type': 'settle', ...record.toJson()});

  void receiveCamera(Map<String, Object?> event) =>
      _append({'type': 'camera', ...event});

  void receiveEngine(Map<String, Object?> event) =>
      _append({'type': 'engine', ...event});

  void _append(Map<String, Object?> json) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${jsonEncode(json)}\n',
      mode: FileMode.append,
    );
  }

  void _pruneOlderRuns() {
    final dir = file.parent;
    if (!dir.existsSync()) return;
    final siblings =
        dir
            .listSync()
            .whereType<File>()
            .where((f) => _isRunFile(f) && f.path != file.path)
            .toList()
          ..sort((a, b) => b.path.compareTo(a.path));
    for (final old in siblings.skip(keepRuns)) {
      old.deleteSync();
    }
  }

  bool _isRunFile(File candidate) {
    final name = candidate.uri.pathSegments.last;
    return name.startsWith('map-') && name.endsWith('.jsonl');
  }
}
