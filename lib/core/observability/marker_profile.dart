/// Per-frame marker-load profiling, written as one JSONL run (the schema in
/// `logviewer/FORMAT.md`). Frame build/raster/total come from
/// [SchedulerBinding.addTimingsCallback]; everything the marker system did
/// between two of those callbacks lands on the frame record that closes the
/// gap, so a flagged frame reads with its own causes attached.
///
/// The frame path only ever appends numbers into preallocated typed buffers.
/// Nothing is formatted, encoded or written to disk until [toJsonl] runs at
/// the end of a run, so a driven movement is never measuring the profiler.
library;

import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io' show ProcessInfo;
import 'dart:typed_data';
import 'dart:ui' show FramePhase;

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/scheduler.dart';

/// Enable via `--dart-define=MARKER_PROFILE=true`, seeding
/// [MarkerProfiler.enabled] the way `MAP_LOG` seeds the settle profiler's.
/// Call sites test the instance, so a test can drive its own profiler with
/// the define off.
const kMarkerProfile = bool.fromEnvironment('MARKER_PROFILE');

/// Frames one run retains. Past it frames are dropped and counted — a
/// profiler that reallocates mid-run would show up as the very frame spike it
/// is there to catch. About 8 minutes at 120 Hz. Tunable.
const int kProfileFrameCapacity = 60000;

/// Events one run retains, dropped and counted past it for the same reason as
/// [kProfileFrameCapacity]. Tunable.
const int kProfileEventCapacity = 240000;

/// Gap between parity samples — see [MarkerProfiler.parityDue]. Frequent
/// enough that a divergence appearing mid-move is caught, rare enough that
/// the sample never rides the paint path at frame cadence. Tunable.
const Duration kParitySampleInterval = Duration(milliseconds: 250);

/// The `frame.events[].type` vocabulary, in `FORMAT.md`'s order. The index is
/// what a recorded event stores, so the wire name lives in exactly one place.
enum ProfileEvent {
  reselect('reselect'),
  publish('publish'),
  engineList('engine_list'),
  pairing('pairing'),
  mediaReq('media_req'),
  decode('decode'),
  leavers('leavers'),
  nullGroundLeaver('null_ground_leaver'),
  gate('gate'),
  occupancy('occupancy'),
  leases('leases'),
  parity('parity'),
  mediaCache('media_cache'),
  binCache('bin_cache'),
  span('span'),
  mediaCacheSize('media_cache_size'),
  memory('memory');

  const ProfileEvent(this.wireName);

  final String wireName;
}

/// One `media_req` lifecycle phase.
enum MediaPhase { start, done, retry }

/// Which cache mutation a `media_cache_size` snapshot followed: a fresh
/// decode landing, an LRU-cap overflow eviction, or the point-set-driven
/// forget that can drop many entries at once (a bulk drop reads the same as
/// a full clear when the whole retained set leaves the point set).
enum MediaCacheSizeCause { insert, evict, clear }

/// The fixed vocabulary a [MarkerProfiler.recordSpan] name comes from — one
/// entry per instrumented synchronous block, so the wire `name` is an index
/// like every other event field, never a string on the measured path.
enum SpanName {
  clusterApply('cluster_apply'),
  sceneBuild('scene_build'),
  enginePublishMint('engine_publish_mint'),
  enginePublishHulls('engine_publish_hulls'),
  drillChoreo('drill_choreo'),
  hullsBuild('hulls_build'),
  clusterMemoMaterialize('cluster_memo_materialize'),
  overlayReconcile('overlay_reconcile'),
  viewportUnproject('viewport_unproject'),
  materializeMemberIds('materialize_member_ids'),
  tapMemberDerive('tap_member_derive');

  const SpanName(this.wireName);

  final String wireName;
}

/// Floor a measured span must clear to be recorded. A Stopwatch reading
/// below it is mostly measurement/scheduling noise, not the block's own
/// cost, and the frames this pass cares about (a drill transition stalling
/// 67-280ms) are lost in tens of milliseconds, not one -- so 1ms clears
/// noise with room to spare while still catching a block only just
/// becoming a contributor. Tunable.
const double kSpanRecordFloorMs = 1.0;

/// A non-frame record — run header, section or move boundary. Allocated per
/// record because there are a few dozen of them in a run; frames and events
/// never allocate.
class _Record {
  _Record({
    required this.kind,
    required this.tMs,
    required this.frameCursor,
    this.id,
    this.section,
    this.name,
    this.desc,
    this.params,
  });

  final String kind;
  final double tMs;

  /// Frames already recorded when this landed — what interleaves the two
  /// streams back into one ordered file.
  final int frameCursor;

  final int? id;
  final int? section;
  final String? name;
  final String? desc;
  final Map<String, Object?>? params;
}

/// Collects one profiling run and serialises it to JSONL. Every recorder
/// no-ops unless [enabled] and a run is open, so an instrumented call site
/// needs its own guard only around work it does purely to feed one.
class MarkerProfiler {
  MarkerProfiler({
    this.enabled = kMarkerProfile,
    this.frameCapacity = kProfileFrameCapacity,
    this.eventCapacity = kProfileEventCapacity,
    this.paritySampleInterval = kParitySampleInterval,
    int Function() rssBytes = _defaultRssBytes,
  }) : _rssBytes = rssBytes; // ignore: prefer_initializing_formals

  final bool enabled;
  final int frameCapacity;
  final int eventCapacity;
  final Duration paritySampleInterval;

  static int _defaultRssBytes() => ProcessInfo.currentRss;

  /// What [moveStart] samples a `memory` reading from -- the same read
  /// `MemoryProbe` uses elsewhere, overridable so a test can feed
  /// deterministic values instead of the process's real one.
  final int Function() _rssBytes;

  /// Log line prefix the runner greps for, mirroring the other profilers'.
  static const logPrefix = '[MARKER_PROFILE]';

  // ── Run state ──────────────────────────────────────────────────────────

  bool _running = false;

  /// Whether a run is open. A recorder reached outside one is measuring
  /// nothing anybody asked for, so it is dropped rather than buffered.
  bool get running => _running;

  final _clock = Stopwatch();
  Map<String, Object?> _header = const {};
  final _records = <_Record>[];
  int _nextId = 0;

  /// [Timeline.now] captured the same moment [_clock] was zeroed — the
  /// shared origin a worker-isolate [Timeline.now] stamp converts against to
  /// land on this run's own millisecond axis (`(stampUs - originUs) / 1000`).
  /// `null` outside a run.
  int? _timelineOriginUs;

  /// See [_timelineOriginUs].
  int? get timelineOriginUs => _timelineOriginUs;

  // ── Frame buffers ──────────────────────────────────────────────────────

  late Float64List _frameT;
  late Float32List _frameBuild;
  late Float32List _frameRaster;
  late Float32List _frameTotal;
  late Int32List _frameEventEnd;
  int _frameCount = 0;
  int _framesDropped = 0;

  /// Engine-clock microseconds added to a [FrameTiming]'s own build start to
  /// put it on [_clock]'s timeline. Fixed from the first timing seen, so
  /// frame spacing is the engine's own and only the run-relative origin
  /// carries the first callback's delivery lag.
  int? _frameClockOffsetUs;

  // ── Event buffers ──────────────────────────────────────────────────────

  late Uint8List _evType;
  late Float32List _evA;
  late Float32List _evB;
  late Float32List _evC;

  /// Fourth event channel — only `bin_cache` uses it (generation).
  late Float32List _evD;

  /// Ids for the one event type that carries a string. Sparse by index, so
  /// the common numeric event never touches a map.
  final _evStrings = <int, String>{};
  int _evCount = 0;
  int _evDropped = 0;

  final _sinceParity = Stopwatch();

  // ── Lifecycle ──────────────────────────────────────────────────────────

  /// Opens a run and starts taking frame timings. [tunables] is dumped into
  /// the header verbatim, so the harness — not this library — owns which
  /// constants a run is comparable across.
  void startRun({
    required String device,
    required String mode,
    required double refreshHz,
    required String frontendSha,
    required bool frontendDirty,
    required String mapPatinaSha,
    required bool mapPatinaDirty,
    required Map<String, Object?> tunables,
    required String date,
    required String label,
    required double speed,
    required List<String> moves,
  }) {
    if (!enabled || _running) return;
    _frameT = Float64List(frameCapacity);
    _frameBuild = Float32List(frameCapacity);
    _frameRaster = Float32List(frameCapacity);
    _frameTotal = Float32List(frameCapacity);
    _frameEventEnd = Int32List(frameCapacity);
    _evType = Uint8List(eventCapacity);
    _evA = Float32List(eventCapacity);
    _evB = Float32List(eventCapacity);
    _evC = Float32List(eventCapacity);
    _evD = Float32List(eventCapacity);
    _header = {
      'device': device,
      'mode': mode,
      'refresh_hz': refreshHz,
      'frontend_sha': frontendSha,
      'frontend_dirty': frontendDirty,
      'map_patina_sha': mapPatinaSha,
      'map_patina_dirty': mapPatinaDirty,
      'tunables': tunables,
      'date': date,
      'label': label,
      'speed': speed,
      'moves': moves,
    };
    _running = true;
    _timelineOriginUs = Timeline.now;
    _clock
      ..reset()
      ..start();
    _sinceParity
      ..reset()
      ..start();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  /// Closes the run and stops taking frame timings. Buffers are kept so
  /// [toJsonl] can still be read off afterwards.
  void endRun() {
    if (!_running) return;
    _running = false;
    _clock.stop();
    _sinceParity.stop();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
  }

  double get _now => _clock.elapsedMicroseconds / 1000;

  // ── Sections and moves ─────────────────────────────────────────────────

  /// Opens a section and returns its id, for the matching [sectionEnd].
  int sectionStart(String name) => _boundary('section_start', name: name);

  void sectionEnd(int id) => _boundary('section_end', id: id);

  /// Opens a move inside section [section] and returns its id. [desc] is the
  /// human-readable line a reader skims; [params] is the same move machine
  /// readable.
  ///
  /// Also samples one `memory` reading here rather than at [moveEnd]: a
  /// `move_end` record closes the move's positional range before the next
  /// frame is emitted, so a reading taken there would land on the first
  /// frame *after* the move instead of inside it.
  int moveStart({
    required int section,
    required String desc,
    required Map<String, Object?> params,
  }) {
    final id = _boundary(
      'move_start',
      section: section,
      desc: desc,
      params: params,
    );
    // Guarded here, not just inside recordMemory, so a closed run never pays
    // for the syscall only to have the event dropped anyway.
    if (_running) recordMemory(_rssBytes());
    return id;
  }

  void moveEnd(int id) => _boundary('move_end', id: id);

  int _boundary(
    String kind, {
    int? id,
    int? section,
    String? name,
    String? desc,
    Map<String, Object?>? params,
  }) {
    if (!_running) return -1;
    final assigned = id ?? _nextId++;
    _records.add(
      _Record(
        kind: kind,
        tMs: _now,
        frameCursor: _frameCount,
        id: assigned,
        section: section,
        name: name,
        desc: desc,
        params: params,
      ),
    );
    return assigned;
  }

  // ── Frame timings ──────────────────────────────────────────────────────

  /// One timings batch. Every event recorded since the previous batch folds
  /// into the batch's first frame: the events fired while that frame was
  /// being produced, and position — not a back-reference — is what associates
  /// them.
  void _onTimings(List<FrameTiming> timings) {
    if (!_running) return;
    for (final timing in timings) {
      if (_frameCount >= frameCapacity) {
        _framesDropped++;
        continue;
      }
      final buildUs = timing.timestampInMicroseconds(FramePhase.buildStart);
      _frameClockOffsetUs ??= _clock.elapsedMicroseconds - buildUs;
      _frameT[_frameCount] = (buildUs + _frameClockOffsetUs!) / 1000;
      _frameBuild[_frameCount] = timing.buildDuration.inMicroseconds / 1000;
      _frameRaster[_frameCount] = timing.rasterDuration.inMicroseconds / 1000;
      _frameTotal[_frameCount] = timing.totalSpan.inMicroseconds / 1000;
      _frameEventEnd[_frameCount] = _evCount;
      _frameCount++;
    }
  }

  /// Test seam: feeds a timings batch straight in, since nothing outside the
  /// scheduler can produce one.
  @visibleForTesting
  void debugRecordTimings(List<FrameTiming> timings) => _onTimings(timings);

  // ── Event recorders ────────────────────────────────────────────────────

  void _event(
    ProfileEvent type, {
    double a = 0,
    double b = 0,
    double c = 0,
    double d = 0,
  }) {
    if (!_running) return;
    if (_evCount >= eventCapacity) {
      _evDropped++;
      return;
    }
    _evType[_evCount] = type.index;
    _evA[_evCount] = a;
    _evB[_evCount] = b;
    _evC[_evCount] = c;
    _evD[_evCount] = d;
    _evCount++;
  }

  /// One preview-selection solve: its wall time and how many marker ids
  /// entered and left the selection.
  void recordReselect({
    required double solveMs,
    required int added,
    required int removed,
  }) => _event(
    ProfileEvent.reselect,
    a: solveMs,
    b: added.toDouble(),
    c: removed.toDouble(),
  );

  /// One scene publish decision — [fired] false means it was suppressed as
  /// content-identical.
  void recordPublish({required bool fired}) =>
      _event(ProfileEvent.publish, a: fired ? 1 : 0);

  /// The engine's marker point list changed identity, with the id counts that
  /// entered and left it.
  void recordEngineList({required int added, required int removed}) => _event(
    ProfileEvent.engineList,
    a: added.toDouble(),
    b: removed.toDouble(),
  );

  /// One projections publish's pairing outcome. A publish that paired with
  /// neither model is the dropped frame Android pays for.
  void recordPairing({required bool tracked, required bool dropped}) =>
      _event(ProfileEvent.pairing, a: tracked ? 1 : 0, b: dropped ? 1 : 0);

  /// One media request lifecycle step; [bytes] is only meaningful on
  /// [MediaPhase.done].
  void recordMediaRequest(MediaPhase phase, {int bytes = 0}) => _event(
    ProfileEvent.mediaReq,
    a: phase.index.toDouble(),
    b: bytes.toDouble(),
  );

  void recordDecode(double ms) => _event(ProfileEvent.decode, a: ms);

  /// Markers currently fading out.
  void recordLeavers(int count) =>
      _event(ProfileEvent.leavers, a: count.toDouble());

  /// A leaver minted with no ground point, so nothing can reproject it while
  /// it fades.
  void recordNullGroundLeaver(String id) {
    if (!_running || _evCount >= eventCapacity) {
      if (_running) _evDropped++;
      return;
    }
    _evStrings[_evCount] = id;
    _event(ProfileEvent.nullGroundLeaver);
  }

  /// The live-camera reselection gate fired, at [escape] — how far past the
  /// last-published quad's own span the live quad had travelled.
  void recordGate(double escape) => _event(ProfileEvent.gate, a: escape);

  /// Marker budget occupancy at a reselect.
  void recordOccupancy({required int used, required int cap}) =>
      _event(ProfileEvent.occupancy, a: used.toDouble(), b: cap.toDouble());

  /// Active destination leases. Nothing mints leases yet, so a run carries
  /// none; the type exists so a run before and after they land compare.
  void recordLeases(int count) =>
      _event(ProfileEvent.leases, a: count.toDouble());

  /// Worst pixel gap this sample between the engine's own published marker
  /// positions and the quad solver's projection of the same ground points.
  void recordParity(double worstPx) => _event(ProfileEvent.parity, a: worstPx);

  /// Whether a media request was served from cache or went to the network.
  void recordMediaCache({required bool hit}) =>
      _event(ProfileEvent.mediaCache, a: hit ? 1 : 0);

  /// One measured block of synchronous UI-thread work: [name] identifies the
  /// call site, [ms] its wall time. Dropped below [kSpanRecordFloorMs] -- a
  /// quiet frame with no `span` may still have done sub-floor work, just
  /// nothing worth a line. Call sites gate the stopwatch itself behind
  /// [running], so this check is about signal, not overhead.
  void recordSpan(SpanName name, double ms) {
    if (ms < kSpanRecordFloorMs) return;
    _event(ProfileEvent.span, a: name.index.toDouble(), b: ms);
  }

  /// A bin lookup's outcome and identity: warm or fresh, which bin, drill
  /// or not, which point-set generation.
  void recordBinCache({
    required bool warm,
    required int bin,
    required bool drill,
    required int generation,
  }) => _event(
    ProfileEvent.binCache,
    a: warm ? 1 : 0,
    b: bin.toDouble(),
    c: drill ? 1 : 0,
    d: generation.toDouble(),
  );

  /// One worker request landing — the `cluster_pass` record (FORMAT.md).
  /// Positioned so it attributes to the frame the reply arrived in.
  void recordClusterPass(Map<String, Object?> fields) {
    if (!_running) return;
    _records.add(
      _Record(
        kind: 'cluster_pass',
        tMs: _now,
        frameCursor: _frameCount,
        params: fields,
      ),
    );
  }

  /// One worker request's phase spans, already converted to run-relative ms
  /// against [timelineOriginUs] — the `worker_spans` record (FORMAT.md).
  /// [spans] elements are `{phase, t0, t1}` maps. Positioned, like
  /// [recordClusterPass], at the frame the reply arrived in — its own span
  /// times precede that position; a reader positions by the times, not by
  /// where the record sits in the file.
  void recordWorkerSpans({
    required List<Map<String, Object?>> spans,
    required String purpose,
  }) {
    if (!_running) return;
    _records.add(
      _Record(
        kind: 'worker_spans',
        tMs: _now,
        frameCursor: _frameCount,
        params: {'purpose': purpose, 'spans': spans},
      ),
    );
  }

  /// One resident-set-size reading, in bytes. Covers the whole process --
  /// native allocations, graphics-driver mappings and the Dart heap
  /// together -- so it reads as a trend line across a run, never a
  /// Dart-heap-only gauge. [moveStart] samples this automatically once per
  /// move; exposed directly since nothing about the reading itself depends
  /// on move boundaries.
  void recordMemory(int rssBytes) =>
      _event(ProfileEvent.memory, a: rssBytes.toDouble());

  /// Composed-image cache occupancy after one mutation: [entries] and
  /// [bytes] (the resident pixel-byte estimate, width*height*4 per image)
  /// are the cache's own running totals, kept incremental by the caller —
  /// this call never walks the cache to produce them.
  void recordMediaCacheSize({
    required int entries,
    required int bytes,
    required MediaCacheSizeCause cause,
  }) => _event(
    ProfileEvent.mediaCacheSize,
    a: entries.toDouble(),
    b: bytes.toDouble(),
    c: cause.index.toDouble(),
  );

  /// Whether a parity sample is due, resetting the interval when it is. The
  /// paint path asks first so it only walks markers on a sampling frame.
  bool parityDue() {
    if (!_running) return false;
    if (_sinceParity.elapsed < paritySampleInterval) return false;
    _sinceParity
      ..reset()
      ..start();
    return true;
  }

  // ── Serialisation ──────────────────────────────────────────────────────

  /// The whole run as JSONL, one record per line, in emission order. Built
  /// once at the end of a run — never mid-run, so no formatting cost ever
  /// lands on a measured frame.
  String toJsonl() {
    // No header means no run was ever opened, so there is nothing to describe
    // — an empty payload rather than a header full of blanks.
    if (_header.isEmpty) return '';
    final out = StringBuffer();
    out.writeln(jsonEncode({'kind': 'run_header', 't': 0, ..._header}));

    var recordIndex = 0;
    var eventCursor = 0;
    var moveOpenAt = 0.0;
    var moveOpen = false;
    for (var frame = 0; frame <= _frameCount; frame++) {
      while (recordIndex < _records.length &&
          _records[recordIndex].frameCursor <= frame) {
        final record = _records[recordIndex++];
        if (record.kind == 'move_start') {
          moveOpen = true;
          moveOpenAt = record.tMs;
        } else if (record.kind == 'move_end') {
          moveOpen = false;
        }
        out.writeln(jsonEncode(_recordJson(record)));
      }
      if (frame == _frameCount) break;
      final eventEnd = _frameEventEnd[frame];
      out.writeln(
        jsonEncode({
          'kind': 'frame',
          't': _round(_frameT[frame]),
          'n': frame,
          'mt': moveOpen ? _round(_frameT[frame] - moveOpenAt) : 0,
          'build_ms': _round(_frameBuild[frame]),
          'raster_ms': _round(_frameRaster[frame]),
          'total_ms': _round(_frameTotal[frame]),
          'events': [
            for (var i = eventCursor; i < eventEnd; i++) _eventJson(i),
          ],
        }),
      );
      eventCursor = eventEnd;
    }

    if (_framesDropped > 0 || _evDropped > 0) {
      out.writeln(
        jsonEncode({
          'kind': 'profiler_note',
          't': _round(_now),
          'frames_dropped': _framesDropped,
          'events_dropped': _evDropped,
        }),
      );
    }
    return out.toString();
  }

  Map<String, Object?> _recordJson(_Record record) => {
    'kind': record.kind,
    't': _round(record.tMs),
    if (record.id != null) 'id': record.id,
    if (record.section != null) 'section': record.section,
    if (record.name != null) 'name': record.name,
    if (record.desc != null) 'desc': record.desc,
    if (record.params != null) 'params': record.params,
  };

  Map<String, Object?> _eventJson(int i) {
    final type = ProfileEvent.values[_evType[i]];
    final a = _evA[i];
    final b = _evB[i];
    final c = _evC[i];
    final d = _evD[i];
    return switch (type) {
      ProfileEvent.reselect => {
        'type': type.wireName,
        'solve_ms': _round(a),
        'added': b.toInt(),
        'removed': c.toInt(),
      },
      ProfileEvent.publish => {
        'type': type.wireName,
        'status': a != 0 ? 'fired' : 'suppressed',
      },
      ProfileEvent.engineList => {
        'type': type.wireName,
        'added': a.toInt(),
        'removed': b.toInt(),
      },
      ProfileEvent.pairing => {
        'type': type.wireName,
        'tracked': a.toInt(),
        'dropped': b.toInt(),
      },
      ProfileEvent.mediaReq => {
        'type': type.wireName,
        'phase': MediaPhase.values[a.toInt()].name,
        if (a.toInt() == MediaPhase.done.index) 'bytes': b.toInt(),
      },
      ProfileEvent.decode => {'type': type.wireName, 'ms': _round(a)},
      ProfileEvent.leavers => {'type': type.wireName, 'count': a.toInt()},
      ProfileEvent.nullGroundLeaver => {
        'type': type.wireName,
        if (_evStrings[i] != null) 'id': _evStrings[i],
      },
      ProfileEvent.gate => {'type': type.wireName, 'escape': _round(a)},
      ProfileEvent.occupancy => {
        'type': type.wireName,
        'used': a.toInt(),
        'cap': b.toInt(),
      },
      ProfileEvent.leases => {'type': type.wireName, 'count': a.toInt()},
      ProfileEvent.parity => {'type': type.wireName, 'worst_px': _round(a)},
      ProfileEvent.mediaCache => {
        'type': type.wireName,
        'result': a != 0 ? 'hit' : 'fetch',
      },
      ProfileEvent.binCache => {
        'type': type.wireName,
        'result': a != 0 ? 'warm' : 'fresh',
        'bin': b.toInt(),
        'drill': c != 0,
        'generation': d.toInt(),
      },
      ProfileEvent.span => {
        'type': type.wireName,
        'name': SpanName.values[a.toInt()].wireName,
        'ms': _round(b),
      },
      ProfileEvent.mediaCacheSize => {
        'type': type.wireName,
        'entries': a.toInt(),
        'bytes': b.toInt(),
        'cause': MediaCacheSizeCause.values[c.toInt()].name,
      },
      ProfileEvent.memory => {'type': type.wireName, 'rss': a.toInt()},
    };
  }

  /// Three decimals is finer than any timing here is honest to, and keeps a
  /// long run's file from carrying float noise on every field.
  double _round(double value) => (value * 1000).roundToDouble() / 1000;

  /// One line naming what the run captured, for a driver log to confirm the
  /// payload exists before anything is torn down.
  String describe() =>
      '$logPrefix frames=$_frameCount events=$_evCount '
      'records=${_records.length} framesDropped=$_framesDropped '
      'eventsDropped=$_evDropped';

  /// Prints [describe] — the one console line this profiler ever emits, and
  /// only when the harness asks for it.
  void logSummary() => debugPrint(describe());
}

/// Shared instance every instrumented call site feeds, for the same reason
/// `settleProfiler` is one: the sites span Riverpod notifiers, widget state
/// and the camera driver, with no single owner to thread an instance down
/// from.
final markerProfiler = MarkerProfiler();
