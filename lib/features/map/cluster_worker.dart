import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/features/map/cluster_worker_session.dart';

/// Worker isolate entry point. Sends [replyPort] back once as its own
/// bootstrap `SendPort` — the client's first received message — which then
/// doubles as the single channel every later [ClusterWorkerReply] rides on.
/// Deliberately has no try/catch: a [ClusterWorkerSession.handle] throw
/// (e.g. an out-of-range `scopeRows`) is meant to escape uncaught and
/// surface as an isolate crash on the client's `onError`/`onExit` ports.
void clusterWorkerMain(SendPort replyPort) {
  final receivePort = ReceivePort();
  replyPort.send(receivePort.sendPort);

  final session = ClusterWorkerSession();

  receivePort.listen((message) {
    final reply = session.handle(message as ClusterWorkerRequest);
    replyPort.send(reply);
  });
}

// ── Compute seam ─────────────────────────────────────────────────────────────

/// The clustering compute seam the clusters notifier depends on and tests
/// fake. Callers always pass both [SetPointsRequest] and [ClusterRequest] on
/// every call — whether [points] actually needs sending anywhere is this
/// seam's decision, not the caller's.
abstract class ClusterCompute {
  /// Runs one clustering pass over [points] under [request]. Completes with
  /// the worker's [ClusterReply], or throws a [ClusterWorkerException] if
  /// the request was rejected, the worker crashed, or this seam has already
  /// been [dispose]d.
  Future<ClusterReply> cluster(SetPointsRequest points, ClusterRequest request);

  /// Releases whatever resources this seam holds (e.g. a worker isolate).
  /// Calls to [cluster] after this throw rather than silently recovering.
  void dispose();
}

/// Thrown by [ClusterCompute.cluster] on any worker failure: a
/// [ClusterErrorReply] ([error]/[stackTrace] copied from it as plain text),
/// an isolate crash, or a call made after [ClusterCompute.dispose].
class ClusterWorkerException implements Exception {
  ClusterWorkerException(this.error, [this.stackTrace = '']);

  final String error;
  final String stackTrace;

  @override
  String toString() => stackTrace.isEmpty
      ? 'ClusterWorkerException: $error'
      : 'ClusterWorkerException: $error\n$stackTrace';
}

// ── Isolate transport ────────────────────────────────────────────────────────

/// The production [ClusterCompute]: spawns [clusterWorkerMain] lazily on the
/// first [cluster] call, keeps exactly one live worker isolate, and
/// transparently respawns it if it crashes.
///
/// Resident-generation tracking: this seam remembers which
/// [SetPointsRequest.generation] it believes the worker currently holds and
/// only sends a new [SetPointsRequest] when a [cluster] call's
/// `points.generation` differs from that belief — the common case (repeated
/// queries over an unchanged point set) pays for one points send, not one
/// per query. A crash or [dispose] forgets that belief: a freshly spawned
/// worker has an empty heap, so the next [cluster] call must re-send points
/// even when its generation number happens to be unchanged from before the
/// crash.
class IsolateClusterWorker implements ClusterCompute {
  Isolate? _isolate;
  ReceivePort? _receivePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  SendPort? _workerSendPort;
  Completer<SendPort>? _handshake;
  Future<void>? _spawnFuture;

  /// `null` means "unknown, resend on next use" — set on every spawn, and
  /// cleared the moment a crash or [dispose] means it can no longer be
  /// trusted.
  int? _residentGeneration;

  final Map<int, Completer<ClusterReply>> _pending = {};

  bool _disposed = false;

  /// Test-only: counts [SetPointsAck]s actually received from the worker —
  /// the one wire-observable proof that a [SetPointsRequest] send was
  /// skipped by the resident-generation fast path, rather than merely
  /// resulting in unchanged cache-hit flags (which the session's own
  /// content-equality check could also produce on a resend).
  @visibleForTesting
  int setPointsAckCount = 0;

  @override
  Future<ClusterReply> cluster(
    SetPointsRequest points,
    ClusterRequest request,
  ) async {
    await _ensureSpawned();
    final sendPort = _workerSendPort!;

    if (_residentGeneration != points.generation) {
      sendPort.send(points);
      _residentGeneration = points.generation;
    }

    final completer = Completer<ClusterReply>();
    _pending[request.requestId] = completer;
    // No await between these two sends: a SendPort's messages are FIFO, so
    // the worker is guaranteed to adopt `points` before it processes
    // `request` regardless — awaiting in between would only add latency,
    // never correctness, since ordering is already the port's guarantee.
    sendPort.send(request);
    return completer.future;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;

    _isolate?.kill(priority: Isolate.immediate);
    _receivePort?.close();
    _errorPort?.close();
    _exitPort?.close();

    // Unblocks a spawn still waiting on the worker's bootstrap SendPort —
    // Isolate.kill can land before the isolate ever runs its first line, so
    // without this the handshake future would hang forever.
    final handshake = _handshake;
    if (handshake != null && !handshake.isCompleted) {
      handshake.completeError(
        ClusterWorkerException('cluster worker disposed'),
      );
    }

    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(
          ClusterWorkerException('cluster worker disposed'),
        );
      }
    }

    _isolate = null;
    _workerSendPort = null;
  }

  Future<void> _ensureSpawned() async {
    if (_disposed) {
      throw ClusterWorkerException('cluster worker disposed');
    }
    if (_workerSendPort != null) return;
    try {
      await (_spawnFuture ??= _spawn());
    } finally {
      _spawnFuture = null;
    }
    if (_disposed) {
      throw ClusterWorkerException('cluster worker disposed');
    }
  }

  Future<void> _spawn() async {
    final receivePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final handshake = Completer<SendPort>();
    _handshake = handshake;
    // dispose() can fail this completer before the `await` below is even
    // reached (it races ahead of Isolate.spawn resolving) — ignore() marks
    // it as intentionally possibly-unhandled so Dart doesn't report that as
    // an unhandled Future error; the real failure still propagates through
    // the awaited line below (ignore() doesn't consume the completion).
    handshake.future.ignore();

    receivePort.listen((message) {
      if (message is SendPort) {
        if (!handshake.isCompleted) handshake.complete(message);
        return;
      }
      _onReply(message as ClusterWorkerReply);
    });
    // Guarded by identity, not just a null check: a dead isolate's error/exit
    // events can still be queued after a respawn has already replaced these
    // fields with a fresh isolate's ports, and a stale event must not tear
    // down a worker it didn't come from.
    errorPort.listen((message) {
      if (identical(_errorPort, errorPort)) _onWorkerDeath('crashed: $message');
    });
    exitPort.listen((_) {
      if (identical(_exitPort, exitPort)) _onWorkerDeath('exited unexpectedly');
    });

    _receivePort = receivePort;
    _errorPort = errorPort;
    _exitPort = exitPort;

    final isolate = await Isolate.spawn(
      clusterWorkerMain,
      receivePort.sendPort,
      onError: errorPort.sendPort,
      onExit: exitPort.sendPort,
    );

    if (_disposed) {
      // dispose() ran while spawning had nothing yet to kill — finish the
      // job now so no isolate is left running past this call.
      isolate.kill(priority: Isolate.immediate);
      receivePort.close();
      errorPort.close();
      exitPort.close();
      if (!handshake.isCompleted) {
        handshake.completeError(
          ClusterWorkerException('cluster worker disposed'),
        );
      }
      return;
    }

    _isolate = isolate;
    _workerSendPort = await handshake.future;
  }

  void _onReply(ClusterWorkerReply reply) {
    switch (reply) {
      case SetPointsAck():
        setPointsAckCount++;
      case ClusterReply():
        _pending.remove(reply.requestId)?.complete(reply);
      case ClusterErrorReply():
        _pending
            .remove(reply.requestId)
            ?.completeError(
              ClusterWorkerException(reply.error, reply.stackTrace),
            );
    }
  }

  void _onWorkerDeath(String reason) {
    final exception = ClusterWorkerException('cluster worker $reason');

    // Covers the (rare) case of a worker dying before ever completing its
    // handshake — without this, a spawn stuck awaiting handshake.future
    // would hang forever instead of failing the cluster() call that
    // triggered it.
    final handshake = _handshake;
    if (handshake != null && !handshake.isCompleted) {
      handshake.completeError(exception);
    }

    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) completer.completeError(exception);
    }

    // A respawned worker is a newborn with an empty heap — forgetting the
    // resident generation forces the next cluster() call to re-send points
    // rather than trusting a generation number a worker that no longer
    // exists once acknowledged.
    _residentGeneration = null;

    _receivePort?.close();
    _errorPort?.close();
    _exitPort?.close();
    _isolate = null;
    _workerSendPort = null;
    _receivePort = null;
    _errorPort = null;
    _exitPort = null;
  }
}

// ── Provider ─────────────────────────────────────────────────────────────────

/// The [ClusterCompute] the app runs. Lazy-spawns on first use so app
/// startup pays nothing for it; [ref.onDispose] kills the isolate so a
/// disposed provider container (production teardown, and every test
/// container) never leaks a worker isolate.
final clusterWorkerProvider = Provider<ClusterCompute>((ref) {
  final worker = IsolateClusterWorker();
  ref.onDispose(worker.dispose);
  return worker;
}, name: 'clusterWorker');
