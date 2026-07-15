import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'fault_log.dart';

/// Forwards every provider failure to [log] automatically, with no
/// per-provider wiring — the automatic feed that catches the deliberate
/// rethrow-after-invalidate sites for free. Kept separate from
/// `ProfilingObserver`: profiling is compile-flag gated and stripped in
/// release, but faults must always be captured.
base class FaultObserver extends ProviderObserver {
  FaultObserver({FaultLog? log}) : log = log ?? faultLog;

  final FaultLog log;

  @override
  void providerDidFail(
    ProviderObserverContext context,
    Object error,
    StackTrace stackTrace,
  ) {
    log.report(
      error,
      stackTrace,
      context: context.provider.name ?? context.provider.runtimeType.toString(),
    );
  }
}
