/// File channel for [DrillProfiler] — the drill-trip counterpart to
/// `MapLogFile` (see `map_log_file.dart`). Appends one
/// `DrillTripSample.toJson()` per line so a session's drill timings can be
/// pulled off the device and read offline.
library;

import 'dart:convert';
import 'dart:io';

import 'drill_profile.dart';

/// Appends one JSON object per line to [file] via
/// [DrillProfiler.onTripClosed], so a kill mid-session loses nothing already
/// written. On construction, deletes older `drill-*.jsonl` siblings of [file]
/// beyond the newest [keepRuns].
class DrillLogFile {
  DrillLogFile(this.file, {this.keepRuns = 4}) {
    _pruneOlderRuns();
  }

  final File file;
  final int keepRuns;

  void receive(DrillTripSample sample) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${jsonEncode(sample.toJson())}\n',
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
    return name.startsWith('drill-') && name.endsWith('.jsonl');
  }
}
