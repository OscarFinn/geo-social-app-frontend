import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/fault.dart';
import 'package:geo_social/core/observability/fault_sink.dart';

void main() {
  group('FileFaultSink', () {
    late Directory tempDir;
    late File file;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('fault_sink_test');
      file = File('${tempDir.path}/faults.log');
    });

    tearDown(() => tempDir.deleteSync(recursive: true));

    Fault fault(String message) => Fault(
          error: StateError(message),
          stack: null,
          timestamp: DateTime.utc(2026),
          context: null,
          fatal: false,
          trail: const [],
        );

    test('writes one JSON object per line and reads it back', () {
      final sink = FileFaultSink(file);

      sink.receive(fault('first'));
      sink.receive(fault('second'));

      final lines = file.readAsLinesSync();
      expect(lines, hasLength(2));

      final first = jsonDecode(lines[0]) as Map<String, dynamic>;
      final second = jsonDecode(lines[1]) as Map<String, dynamic>;
      expect(first['error'], contains('first'));
      expect(second['error'], contains('second'));
    });

    test('creates the parent directory if missing', () {
      final nested = File('${tempDir.path}/nested/dir/faults.log');
      final sink = FileFaultSink(nested);

      sink.receive(fault('first'));

      expect(nested.existsSync(), isTrue);
    });

    test('evicts the oldest lines once the size cap is exceeded', () {
      final sink = FileFaultSink(file, maxBytes: 200);

      for (var i = 0; i < 20; i++) {
        sink.receive(fault('message number $i'));
      }

      expect(file.lengthSync(), lessThanOrEqualTo(200));

      final lines = file.readAsLinesSync();
      // The oldest entries must be the ones evicted, not the newest.
      expect(lines.last, contains('message number 19'));
      expect(lines.any((l) => l.contains('message number 0')), isFalse);
    });
  });
}
