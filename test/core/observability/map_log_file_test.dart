import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/map_log_file.dart';
import 'package:geo_social/core/observability/settle_profile.dart';

void main() {
  group('MapLogFile', () {
    late Directory tempDir;
    late File file;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('map_log_file_test');
      file = File('${tempDir.path}/map-20260815-120000.jsonl');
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

    group('settle entries', () {
      test('writes one JSON object per line, tagged and carrying the '
          'record\'s own JSON', () {
        final sink = MapLogFile(file);
        final first = record(1);
        final second = record(2);

        sink.receiveSettle(first);
        sink.receiveSettle(second);

        final lines = file.readAsLinesSync();
        expect(lines, hasLength(2));
        expect(jsonDecode(lines[0]), {'type': 'settle', ...first.toJson()});
        expect(jsonDecode(lines[1]), {'type': 'settle', ...second.toJson()});
      });

      test('creates the parent directory if missing', () {
        final nested = File('${tempDir.path}/nested/dir/map-run.jsonl');
        final sink = MapLogFile(nested);

        sink.receiveSettle(record(1));

        expect(nested.existsSync(), isTrue);
      });
    });

    group('camera entries', () {
      test('writes the event map tagged as type camera', () {
        final sink = MapLogFile(file);

        sink.receiveCamera({'event': 'drill_tap', 'leaderId': 'abc'});

        final lines = file.readAsLinesSync();
        expect(lines, hasLength(1));
        expect(jsonDecode(lines[0]), {
          'type': 'camera',
          'event': 'drill_tap',
          'leaderId': 'abc',
        });
      });

      test('interleaves with settle entries in write order', () {
        final sink = MapLogFile(file);

        sink.receiveSettle(record(1));
        sink.receiveCamera({'event': 'drill_pend_set'});

        final lines = file.readAsLinesSync();
        expect(jsonDecode(lines[0]), containsPair('type', 'settle'));
        expect(jsonDecode(lines[1]), containsPair('type', 'camera'));
      });
    });

    group('engine entries', () {
      test('writes the event map tagged as type engine', () {
        final sink = MapLogFile(file);

        sink.receiveEngine({'event': 'wake', 'source': 'touch_down'});

        final lines = file.readAsLinesSync();
        expect(lines, hasLength(1));
        expect(jsonDecode(lines[0]), {
          'type': 'engine',
          'event': 'wake',
          'source': 'touch_down',
        });
      });

      test('interleaves with camera and settle entries in write order', () {
        final sink = MapLogFile(file);

        sink.receiveSettle(record(1));
        sink.receiveCamera({'event': 'drill_pend_set'});
        sink.receiveEngine({'event': 'sleep'});

        final lines = file.readAsLinesSync();
        expect(jsonDecode(lines[0]), containsPair('type', 'settle'));
        expect(jsonDecode(lines[1]), containsPair('type', 'camera'));
        expect(jsonDecode(lines[2]), containsPair('type', 'engine'));
      });
    });

    test('keeps the newest 4 run files, deleting older ones', () {
      final names = [
        'map-20260810-000001.jsonl',
        'map-20260811-000001.jsonl',
        'map-20260812-000001.jsonl',
        'map-20260813-000001.jsonl',
        'map-20260814-000001.jsonl',
        'map-20260815-000001.jsonl',
      ];
      for (final name in names) {
        File('${tempDir.path}/$name').writeAsStringSync('');
      }

      MapLogFile(file); // this run's own file, not among the six above

      final remaining = tempDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toSet();
      expect(remaining, {
        'map-20260812-000001.jsonl',
        'map-20260813-000001.jsonl',
        'map-20260814-000001.jsonl',
        'map-20260815-000001.jsonl',
      });
    });

    test('ignores files that don\'t match the map run naming pattern', () {
      File('${tempDir.path}/other.log').writeAsStringSync('');

      MapLogFile(file);

      expect(File('${tempDir.path}/other.log').existsSync(), isTrue);
    });
  });
}
