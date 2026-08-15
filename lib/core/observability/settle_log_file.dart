/// File channel for [SettleProfiler] — the counterpart to `FileFaultSink`
/// (see `fault_sink.dart`) for settle profiling. Appends the full
/// `SettleRecord.toJson()` shape, one line per settle, so a whole session's
/// profiling can be pulled off the device and read offline; see
/// `settle_profile.dart` for why this channel carries the full record
/// rather than the summary the live log line prints.
library;

import 'dart:convert';
import 'dart:io';

import 'settle_profile.dart';

/// Appends one JSON object per line to [file] via
/// [SettleProfiler.onSettleClosed], so a kill mid-session loses nothing
/// already written. On construction, deletes older `settle-*.jsonl` siblings
/// of [file] beyond the newest [keepRuns], so repeated runs don't accumulate
/// without bound — nothing is evicted within a run, unlike `FileFaultSink`:
/// a profiling session wants its whole history, and a long session is
/// single-digit MB.
class SettleLogFile {
  SettleLogFile(this.file, {this.keepRuns = 4}) {
    _pruneOlderRuns();
  }

  final File file;
  final int keepRuns;

  void receive(SettleRecord record) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${jsonEncode(record.toJson())}\n',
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
    return name.startsWith('settle-') && name.endsWith('.jsonl');
  }
}
