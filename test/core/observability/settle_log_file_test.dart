import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/settle_log_file.dart';
import 'package:geo_social/core/observability/settle_profile.dart';

void main() {
  group('SettleLogFile', () {
    late Directory tempDir;
    late File file;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('settle_log_file_test');
      file = File('${tempDir.path}/settle-20260815-120000.jsonl');
    });

    tearDown(() => tempDir.deleteSync(recursive: true));

    /// A record with just enough content to be told apart from another.
    SettleRecord record(int thumbnailFetches) {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      for (var i = 0; i < thumbnailFetches; i++) {
        profiler.recordThumbnailFetch();
      }
      profiler.beginSettle(); // finalizes into history
      return profiler.records.first;
    }

    test('writes one JSON object per line, parseable back to the record\'s '
        'JSON', () {
      final sink = SettleLogFile(file);
      final first = record(1);
      final second = record(2);

      sink.receive(first);
      sink.receive(second);

      final lines = file.readAsLinesSync();
      expect(lines, hasLength(2));
      expect(jsonDecode(lines[0]), first.toJson());
      expect(jsonDecode(lines[1]), second.toJson());
    });

    test('creates the parent directory if missing', () {
      final nested = File('${tempDir.path}/nested/dir/settle-run.jsonl');
      final sink = SettleLogFile(nested);

      sink.receive(record(1));

      expect(nested.existsSync(), isTrue);
    });

    test('keeps the newest 4 run files, deleting older ones', () {
      final names = [
        'settle-20260810-000001.jsonl',
        'settle-20260811-000001.jsonl',
        'settle-20260812-000001.jsonl',
        'settle-20260813-000001.jsonl',
        'settle-20260814-000001.jsonl',
        'settle-20260815-000001.jsonl',
      ];
      for (final name in names) {
        File('${tempDir.path}/$name').writeAsStringSync('');
      }

      SettleLogFile(file); // this run's own file, not among the six above

      final remaining = tempDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toSet();
      expect(remaining, {
        'settle-20260812-000001.jsonl',
        'settle-20260813-000001.jsonl',
        'settle-20260814-000001.jsonl',
        'settle-20260815-000001.jsonl',
      });
    });

    test('ignores files that don\'t match the settle run naming pattern', () {
      File('${tempDir.path}/other.log').writeAsStringSync('');

      SettleLogFile(file);

      expect(File('${tempDir.path}/other.log').existsSync(), isTrue);
    });
  });
}
