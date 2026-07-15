/// App-global network round-trip baseline, sourced from `/health`.
///
/// [checkServerHealth] is the raw single probe. [NetworkHealthNotifier]
/// layers a burst-and-min refresh policy on top of it, deliberately without
/// smoothing — see [NetworkHealthNotifier.ensureFresh] — so a place with a
/// slow network never has its rtt baseline dragged down by a fast one
/// visited earlier in the session, or vice versa.
library;

import 'dart:async';
import 'dart:developer' as dev;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/network/client.dart';

/// One raw round trip to `/health`. Dio throws on a non-2xx response by
/// default, so any probe that completes at all is a valid sample —
/// [statusCode] is carried for callers that want it, not for validation.
Future<({int? statusCode, double? rttMs})> checkServerHealth() async {
  final stopwatch = Stopwatch()..start();
  final response = await dio.get('/health');
  stopwatch.stop();
  return (
    statusCode: response.statusCode,
    rttMs: stopwatch.elapsedMicroseconds / 1000.0,
  );
}

/// Injection seam for [NetworkHealthNotifier]'s probe function, so tests can
/// fake `/health` timing without touching the global [dio] singleton —
/// mirrors how the map feature's `mapApiProvider` is faked.
final healthProbeProvider =
    Provider<Future<({int? statusCode, double? rttMs})> Function()>(
      (ref) => checkServerHealth,
      name: 'healthProbe',
    );

const _kDefaultMaxAge = Duration(seconds: 60);
const _kBurstSize = 3;

/// The current health-rtt baseline; both fields are null until the first
/// successful [NetworkHealthNotifier.ensureFresh] burst.
class NetworkHealth {
  const NetworkHealth({this.rttMs, this.measuredAt});

  final double? rttMs;
  final DateTime? measuredAt;
}

/// Refreshes and holds [NetworkHealth] for the whole app.
///
/// A refresh fires [_kBurstSize] probes sequentially and keeps the min:
/// jitter only ever adds to a probe's true rtt, so the min across a burst
/// recovers the baseline, and probe #1's connection-setup cost is discarded
/// by it. Sequential rather than parallel, so only the first probe pays
/// that setup cost — parallel probes would each open their own connection.
class NetworkHealthNotifier extends Notifier<NetworkHealth> {
  Completer<double>? _ongoingBurst;

  @override
  NetworkHealth build() => const NetworkHealth();

  /// Returns the current rtt baseline, running a fresh burst first if the
  /// held value is missing or older than [maxAge]. Concurrent callers share
  /// one in-flight burst. A burst that fails falls back to the stale held
  /// value when one exists; with nothing held, the failure propagates —
  /// there is no fallback rtt to invent.
  Future<double> ensureFresh({Duration maxAge = _kDefaultMaxAge}) {
    final held = state;
    final measuredAt = held.measuredAt;
    if (held.rttMs != null &&
        measuredAt != null &&
        DateTime.now().difference(measuredAt) < maxAge) {
      return Future.value(held.rttMs);
    }

    final ongoing = _ongoingBurst;
    if (ongoing != null) return ongoing.future;

    final completer = Completer<double>();
    _ongoingBurst = completer;
    _runBurst(completer);
    return completer.future;
  }

  Future<void> _runBurst(Completer<double> completer) async {
    try {
      final rttMs = await _probeBurst();
      state = NetworkHealth(rttMs: rttMs, measuredAt: DateTime.now());
      completer.complete(rttMs);
    } catch (e, st) {
      final stale = state.rttMs;
      if (stale != null) {
        completer.complete(stale);
      } else {
        completer.completeError(e, st);
      }
    } finally {
      _ongoingBurst = null;
    }
  }

  Future<double> _probeBurst() async {
    final probe = ref.read(healthProbeProvider);
    double? min;
    for (var i = 0; i < _kBurstSize; i++) {
      final rttMs = (await probe()).rttMs;
      dev.log('Probe: $i, healthRttMs: $rttMs', name: 'health');
      if (rttMs != null && (min == null || rttMs < min)) min = rttMs;
    }
    if (min == null) {
      throw StateError('health probe burst returned no rtt sample');
    }
    return min;
  }
}

final networkHealthProvider =
    NotifierProvider<NetworkHealthNotifier, NetworkHealth>(
      NetworkHealthNotifier.new,
      name: 'networkHealth',
    );
