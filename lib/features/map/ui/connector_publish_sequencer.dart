/// Sequences writes to the connector GeoJSON source — publish and hide
/// alike — through one injected [write], so a write superseded before it
/// lands can never clobber a newer one's content and the [shown] flag only
/// ever reflects whichever write is actually current. Follows
/// `clustersProvider`'s latest-wins coalescing: at most one write in flight,
/// one pending slot, so a burst of requests made while busy costs the write
/// already running plus one, and every request in between is discarded
/// rather than written.
///
/// Plain and Riverpod-free by design — the land-check and coalescing are
/// unit-testable against a bare injected [write], with no map controller.
///
/// [publish] also skips the write outright when its built content is already
/// current — landed, in flight, or pending all count — since a wholesale
/// source replace re-fades every placed symbol and an identical write would
/// pay for that flash for nothing.
class ConnectorPublishSequencer {
  ConnectorPublishSequencer({required this.write, this.onLanded});

  /// Performs one write to the connector source (e.g. the controller's
  /// `setGeoJsonSource`) for whichever request currently owns the in-flight
  /// slot.
  final Future<void> Function(Map<String, dynamic> source) write;

  /// Reports a write that landed, succeeded, and was not superseded — the only
  /// case where the source holds what was asked for.
  final void Function(bool shown)? onLanded;

  static const _emptySource = {
    'type': 'FeatureCollection',
    'features': <Map<String, dynamic>>[],
  };

  int _sequence = 0;
  int? _inFlightSeq;
  ({int seq, Map<String, dynamic> source, bool shown})? _pending;

  bool _shown = false;

  /// The content of whichever request the content guard currently treats as
  /// already current: the most recent one [publish] let through, whether it
  /// has landed, is in flight, or is waiting in [_pending] — all three are
  /// "about to hold" the same content, so none of them differs from what a
  /// fresh identical request would write. Cleared to `null` when a write
  /// fails with nothing requested since, because a failed write's actual
  /// effect on the source is unknown and can't be trusted as a comparison
  /// baseline — mirroring why [_requestedShown] exists separately from
  /// [_shown].
  Map<String, dynamic>? _requestedSource;

  /// Whether connectors are on the map right now. Flips only once the write
  /// that decided it has actually landed and nothing newer has superseded it
  /// in the meantime — never optimistically ahead of the write itself.
  bool get shown => _shown;

  /// The `shown` value of the most recent request, whether it has already
  /// dispatched or is still waiting in [_pending] — ahead of [shown]
  /// whenever a write hasn't landed yet. [hide] reads this rather than
  /// [shown] to decide whether there's still anything worth clearing:
  /// [shown] can read false while a publish is in flight behind it, and
  /// skipping [hide] on that stale read would leave the source filled once
  /// the publish lands, after the very gesture that asked to clear it.
  bool _requestedShown = false;

  /// Publishes [source] through the sequenced path, or skips the write
  /// entirely when [source] is identical to [_requestedSource] — the content
  /// guard. [shown] is whatever the caller already knows the source will
  /// hold once this write is confirmed the winner — [source]'s own feature
  /// count for a real publish, always `false` for [hide] — since only the
  /// caller knows what counts as content.
  void publish(Map<String, dynamic> source, {required bool shown}) {
    final current = _requestedSource;
    if (current != null && _sourceEquals(source, current)) return;
    _request(source, shown: shown);
  }

  /// Clears the connector source through the same sequenced path as
  /// [publish], removing the race an unsequenced clear has: a camera move
  /// arriving mid-write empties a source that a publish is about to fill, by
  /// construction rather than by ordering luck. A no-op once nothing
  /// requested is still showing or in flight (see [_requestedShown]), so a
  /// continuous gesture's stream of move events pays for the clear once,
  /// not once per frame.
  void hide() {
    if (!_requestedShown) return;
    _request(_emptySource, shown: false);
  }

  void _request(Map<String, dynamic> source, {required bool shown}) {
    final seq = ++_sequence;
    _requestedShown = shown;
    _requestedSource = source;
    if (_inFlightSeq != null) {
      _pending = (seq: seq, source: source, shown: shown);
      return;
    }
    _dispatch(seq, source, shown);
  }

  void _dispatch(int seq, Map<String, dynamic> source, bool shown) {
    _inFlightSeq = seq;
    write(source).then(
      (_) => _land(seq, shown),
      // A failed write must still release the in-flight slot, or the
      // sequencer wedges and nothing ever publishes again. The flag stays
      // untouched — the source's real state is unknown — and the next
      // landed write corrects it.
      onError: (Object _) => _land(seq, null),
    );
  }

  /// A write lands here whether or not anything has superseded it since it
  /// was dispatched. [seq] no longer matching [_sequence] means a newer
  /// request arrived while this one was in flight — coalesced into
  /// [_pending] and dispatched below — so this write's [shown] is stale and
  /// must not overwrite the flag or clear the content guard. A null [shown]
  /// marks a failed write: the slot is released and any pending request
  /// dispatches, but the flag keeps its last confirmed value while the
  /// content guard's baseline is cleared instead.
  void _land(int seq, bool? shown) {
    _inFlightSeq = null;
    if (seq == _sequence) {
      if (shown != null) {
        _shown = shown;
        onLanded?.call(shown);
      } else {
        // Nothing has been requested since this one failed, so it was the
        // content guard's comparison baseline — and a failed write leaves the
        // source's real content unknown, so that baseline can no longer be
        // trusted.
        _requestedSource = null;
      }
    }
    final pending = _pending;
    if (pending == null) return;
    _pending = null;
    _dispatch(pending.seq, pending.source, pending.shown);
  }
}

/// Structural equality for GeoJSON source maps. `Map` and `List` compare by
/// identity in Dart, so two independently-built but content-identical
/// sources — exactly what the content guard needs to recognise — would
/// otherwise never compare equal.
bool _sourceEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !_sourceEquals(a[key], b[key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_sourceEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
