import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'fault.dart';

/// Receives completed [Fault] records. [FaultLog] still attempts every sink
/// even when an earlier one throws, but a throwing sink loses its own
/// record — implementations should avoid throwing where practical.
abstract interface class FaultSink {
  void receive(Fault fault);
}

/// Prints each fault via [debugPrint] — visible to an attached debugger or
/// console, gone once the process exits.
class ConsoleFaultSink implements FaultSink {
  @override
  void receive(Fault fault) =>
      debugPrint('[FAULT] ${jsonEncode(fault.toJson())}');
}

/// Appends one JSON object per line to [file] so a fault survives a crash
/// mid-write and is readable on the next launch. [maxBytes] bounds the file:
/// once exceeded, the oldest lines are evicted first.
class FileFaultSink implements FaultSink {
  FileFaultSink(this.file, {this.maxBytes = 512 * 1024});

  final File file;
  final int maxBytes;

  @override
  void receive(Fault fault) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${jsonEncode(fault.toJson())}\n',
      mode: FileMode.append,
    );
    _evictIfOversize();
  }

  void _evictIfOversize() {
    if (!file.existsSync() || file.lengthSync() <= maxBytes) return;

    final lines = file.readAsLinesSync();
    final kept = <String>[];
    var size = 0;
    // Walk from the newest line backward, keeping the suffix that fits under
    // the cap — this evicts the oldest entries first.
    for (final line in lines.reversed) {
      final lineSize = line.length + 1;
      if (size + lineSize > maxBytes) break;
      kept.insert(0, line);
      size += lineSize;
    }
    file.writeAsStringSync(kept.map((l) => '$l\n').join());
  }
}
