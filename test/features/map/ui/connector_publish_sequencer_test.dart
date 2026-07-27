import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/features/map/ui/connector_publish_sequencer.dart';

/// A controllable stand-in for the real write (`setGeoJsonSource`): every
/// call is recorded and left uncompleted until the test explicitly lands it,
/// so a test can dispatch a write, inspect state while it's still in flight,
/// and only then let it land.
class _RecordingWrite {
  final calls = <Map<String, dynamic>>[];
  final _completers = <Completer<void>>[];

  Future<void> call(Map<String, dynamic> source) {
    calls.add(source);
    final completer = Completer<void>();
    _completers.add(completer);
    return completer.future;
  }

  /// Completes the [index]th dispatched write (`0` is the first).
  void land(int index) => _completers[index].complete();

  /// Fails the [index]th dispatched write.
  void fail(int index) =>
      _completers[index].completeError(StateError('write failed'));
}

Map<String, dynamic> _source(String id) => {
  'type': 'FeatureCollection',
  'features': [
    {'id': id},
  ],
};

const _empty = {
  'type': 'FeatureCollection',
  'features': <Map<String, dynamic>>[],
};

/// Flushes the microtask queue a completed write's `.then()` chain runs on —
/// `Future.delayed` yields to the event loop, which only runs after every
/// pending microtask has drained, so one call is enough regardless of how
/// many `.then()`s are chained underneath.
Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  group('ConnectorPublishSequencer', () {
    test(
      'a stale write lands as a no-op: it neither sets the shown flag nor '
      'blocks the request that superseded it from dispatching',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true);
        sequencer.hide(); // supersedes the still-in-flight publish above

        write.land(0); // the stale publish lands
        await _flush();

        expect(
          sequencer.shown,
          isFalse,
          reason: 'the stale publish must not have set the flag',
        );
        expect(
          write.calls.length,
          2,
          reason:
              'the superseding hide must dispatch the moment the stale '
              'write frees the in-flight slot',
        );
        expect(write.calls[1], _empty);
      },
    );

    test(
      'the flag flips only after the winning write lands, never before',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true);
        expect(sequencer.shown, isFalse);

        write.land(0);
        await _flush();
        expect(sequencer.shown, isTrue);
      },
    );

    test(
      'hide requested behind an in-flight publish supersedes it',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true);
        sequencer.hide();

        write.land(0);
        await _flush();
        write.land(1);
        await _flush();

        expect(sequencer.shown, isFalse);
        expect(write.calls.last, _empty);
      },
    );

    test('publish requested behind an in-flight hide supersedes it', () async {
      final write = _RecordingWrite();
      final sequencer = ConnectorPublishSequencer(write: write.call);

      // Primes _requestedShown so the hide() below actually dispatches
      // rather than no-op'ing as "nothing to clear".
      sequencer.publish(_source('seed'), shown: true);
      write.land(0);
      await _flush();

      sequencer.hide();
      sequencer.publish(_source('b'), shown: true);

      write.land(1); // the hide lands, stale — superseded by the publish
      await _flush();
      write.land(2); // the publish lands, winning
      await _flush();

      expect(sequencer.shown, isTrue);
      expect(write.calls.last, _source('b'));
    });

    test(
      'coalescing never writes an intermediate state: only the latest of '
      'several requests made while busy ever reaches write()',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true); // dispatches immediately
        sequencer.publish(_source('b'), shown: true); // coalesced pending
        sequencer.publish(_source('c'), shown: true); // overwrites the pending

        write.land(0);
        await _flush();

        expect(write.calls.length, 2);
        expect(write.calls[1], _source('c'));
      },
    );

    test('hide is a no-op before anything has ever been requested shown', () {
      final write = _RecordingWrite();
      final sequencer = ConnectorPublishSequencer(write: write.call);

      sequencer.hide();

      expect(write.calls, isEmpty);
    });

    test(
      'hide still dispatches while a publish is in flight, even though the '
      'shown flag has not landed true yet — the race this sequencing exists '
      'to remove',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true);
        expect(sequencer.shown, isFalse); // hasn't landed yet

        sequencer.hide();

        write.land(0);
        await _flush();
        write.land(1);
        await _flush();

        expect(sequencer.shown, isFalse);
        expect(write.calls.last, _empty);
      },
    );

    test(
      'a failed write releases the in-flight slot without touching the flag: '
      'the pending request still dispatches and lands normally',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true);
        sequencer.publish(_source('b'), shown: true); // pending behind a

        write.fail(0);
        await _flush();

        expect(sequencer.shown, isFalse); // failure never flips the flag
        expect(write.calls, hasLength(2)); // b dispatched despite a's failure

        write.land(1);
        await _flush();

        expect(sequencer.shown, isTrue);
        expect(write.calls.last, _source('b'));
      },
    );
  });

  group('ConnectorPublishSequencer content guard', () {
    test(
      'an identical repeat publish performs one write',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true);
        sequencer.publish(_source('a'), shown: true); // identical, skipped

        write.land(0);
        await _flush();

        expect(write.calls, hasLength(1));
        expect(sequencer.shown, isTrue);
      },
    );

    test('changed content publishes normally', () async {
      final write = _RecordingWrite();
      final sequencer = ConnectorPublishSequencer(write: write.call);

      sequencer.publish(_source('a'), shown: true);
      write.land(0);
      await _flush();

      sequencer.publish(_source('b'), shown: true);

      expect(write.calls, hasLength(2));
      expect(write.calls.last, _source('b'));
    });

    test(
      'identical content after a failed write is written again',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true);
        write.fail(0);
        await _flush();

        sequencer.publish(_source('a'), shown: true);

        expect(write.calls, hasLength(2));
        expect(write.calls.last, _source('a'));
      },
    );

    test(
      'hide followed by a republish of the same content writes again',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true);
        write.land(0);
        await _flush();

        sequencer.hide();
        write.land(1);
        await _flush();

        sequencer.publish(_source('a'), shown: true);

        expect(write.calls, hasLength(3));
        expect(write.calls.last, _source('a'));
      },
    );

    test(
      'a skipped request leaves the sequencer state untouched: neither an '
      'extra write nor a corrupted _requestedShown for hide to read next',
      () async {
        final write = _RecordingWrite();
        final sequencer = ConnectorPublishSequencer(write: write.call);

        sequencer.publish(_source('a'), shown: true);
        write.land(0);
        await _flush();

        sequencer.publish(_source('a'), shown: true); // identical, skipped

        sequencer.hide();
        write.land(1);
        await _flush();

        expect(
          write.calls,
          hasLength(2),
          reason: 'the skipped duplicate must not have written anything',
        );
        expect(write.calls.last, _empty);
        expect(sequencer.shown, isFalse);
      },
    );
  });

  group('ConnectorPublishSequencer onLanded', () {
    test('reports once, and only after the write has landed', () async {
      final write = _RecordingWrite();
      final landed = <bool>[];
      final sequencer = ConnectorPublishSequencer(
        write: write.call,
        onLanded: landed.add,
      );

      sequencer.publish(_source('a'), shown: true);
      expect(
        landed,
        isEmpty,
        reason: 'a dispatched write has not landed yet',
      );

      write.land(0);
      await _flush();

      expect(landed, [true]);
    });

    test('a landed hide reports not-shown', () async {
      final write = _RecordingWrite();
      final landed = <bool>[];
      final sequencer = ConnectorPublishSequencer(
        write: write.call,
        onLanded: landed.add,
      );

      sequencer.publish(_source('a'), shown: true);
      write.land(0);
      await _flush();

      sequencer.hide();
      write.land(1);
      await _flush();

      expect(landed, [true, false]);
    });

    test('a request the content guard skips reports nothing', () async {
      final write = _RecordingWrite();
      final landed = <bool>[];
      final sequencer = ConnectorPublishSequencer(
        write: write.call,
        onLanded: landed.add,
      );

      sequencer.publish(_source('a'), shown: true);
      write.land(0);
      await _flush();

      sequencer.publish(_source('a'), shown: true); // identical, skipped

      expect(
        landed,
        [true],
        reason: 'a skipped request performs no write, so nothing lands',
      );
    });

    test(
      'a superseded write reports nothing; only the winner reports',
      () async {
        final write = _RecordingWrite();
        final landed = <bool>[];
        final sequencer = ConnectorPublishSequencer(
          write: write.call,
          onLanded: landed.add,
        );

        sequencer.publish(_source('a'), shown: true);
        sequencer.hide(); // supersedes the still-in-flight publish

        write.land(0);
        await _flush();

        expect(
          landed,
          isEmpty,
          reason:
              'the superseded publish must not report content that is '
              'already on its way to being replaced',
        );

        write.land(1);
        await _flush();

        expect(landed, [false]);
      },
    );

    test('a failed write reports nothing', () async {
      final write = _RecordingWrite();
      final landed = <bool>[];
      final sequencer = ConnectorPublishSequencer(
        write: write.call,
        onLanded: landed.add,
      );

      sequencer.publish(_source('a'), shown: true);
      write.fail(0);
      await _flush();

      expect(
        landed,
        isEmpty,
        reason: "a failed write leaves the source's real content unknown",
      );
    });
  });
}
