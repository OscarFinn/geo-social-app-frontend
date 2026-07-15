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
const _kMinProbes = 3;
const _kMaxProbes = 8;

/// How close a sample must land to the running min, ratio-based in either
/// direction, to count as a *confirmation* of that min rather than a further
/// descent down the warm-up ladder.
const _kConfirmTolerance = 0.25;

/// The current health-rtt baseline; both fields are null until the first
/// successful [NetworkHealthNotifier.ensureFresh] burst.
class NetworkHealth {
  const NetworkHealth({this.rttMs, this.measuredAt});

  final double? rttMs;
  final DateTime? measuredAt;
}

/// Refreshes and holds [NetworkHealth] for the whole app.
///
/// A refresh fires probes sequentially and keeps the running min: jitter
/// only ever adds to a probe's true rtt, so the min across a burst recovers
/// the baseline. The burst runs until that min is *confirmed* rather than
/// for a fixed count, because the warm-up ladder — DNS + connection setup on
/// probe 1, TLS, radio promotion, TCP slow start — can outlast any fixed
/// number of probes; stopping on a fixed count risks caching an inflated
/// warm-up sample for up to [_kDefaultMaxAge]. A sample that *reproduces* the
/// running min is evidence the repeatable floor has been reached, so
/// confirmation compares each new sample against the min, not against the
/// previous sample — two adjacent slow samples prove nothing on their own,
/// and a sample that merely improves the min by a lot is still descending
/// the ladder rather than confirming it. See [_probeBurst] for the exact
/// stopping rule. Sequential rather than parallel, so only the first probe
/// pays connection-setup cost — parallel probes would each open their own
/// connection.
class NetworkHealthNotifier extends Notifier<NetworkHealth> {
  Completer<double>? _ongoingBurst;

  @override
  NetworkHealth build() => const NetworkHealth();

  String probeLog = '';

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
      dev.log('final healthRtt: $rttMs\n $probeLog', name: 'health');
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

  /// Runs at least [_kMinProbes] probes, never more than [_kMaxProbes], and
  /// stops early once a sample confirms the running min — see the class doc
  /// for why confirmation, rather than a fixed count, is the stopping rule.
  /// Hitting the cap unconfirmed still stores the min reached so far, since
  /// an unbounded burst isn't acceptable either.
  Future<double> _probeBurst() async {
    final probe = ref.read(healthProbeProvider);
    double? min;
    var count = 0;
    while (true) {
      final minBefore = min;
      final rttMs = (await probe()).rttMs;
      count++;
      probeLog += 'Probe: $count, healthRttMs: $rttMs\n';
      if (rttMs != null && (min == null || rttMs < min)) min = rttMs;

      final confirmed =
          minBefore != null && rttMs != null && _confirms(rttMs, minBefore);
      if (count >= _kMaxProbes || (count >= _kMinProbes && confirmed)) break;
    }
    if (min == null) {
      throw StateError('health probe burst returned no rtt sample');
    }
    return min;
  }

  /// Whether [sample] lands within [_kConfirmTolerance] of [minBefore],
  /// ratio-based in either direction — the two could as easily be a slower
  /// sample confirming a lower min, or a faster one confirming a higher min.
  bool _confirms(double sample, double minBefore) {
    final ratio = sample >= minBefore ? sample / minBefore : minBefore / sample;
    return ratio <= 1 + _kConfirmTolerance;
  }
}

final networkHealthProvider =
    NotifierProvider<NetworkHealthNotifier, NetworkHealth>(
      NetworkHealthNotifier.new,
      name: 'networkHealth',
    );
