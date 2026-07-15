/// A low-frequency, high-signal event recorded onto [FaultLog]'s ring buffer
/// — screen opened, API call failed, sweep aborted. Per the privacy rule,
/// [message] carries identifiers and shape only, never raw content or
/// precise location.
class Breadcrumb {
  const Breadcrumb({
    required this.timestamp,
    required this.category,
    required this.message,
  });

  final DateTime timestamp;
  final String category;
  final String message;

  Map<String, dynamic> toJson() => {
    'timestamp': timestamp.toIso8601String(),
    'category': category,
    'message': message,
  };
}

/// A captured error with the breadcrumb trail leading up to it attached, so
/// a fault read back cold (e.g. after a crash) carries its own context.
/// [fatal] distinguishes an error the app could not recover from (framework,
/// zone or platform level) from a caught exception that was still reported.
class Fault {
  const Fault({
    required this.error,
    required this.stack,
    required this.timestamp,
    required this.fatal,
    required this.trail,
    this.context,
  });

  final Object error;
  final StackTrace? stack;
  final DateTime timestamp;

  /// Free-text tag naming where the fault came from (e.g. a provider name
  /// or call site) — never the data the call was operating on.
  final String? context;
  final bool fatal;
  final List<Breadcrumb> trail;

  Map<String, dynamic> toJson() => {
    'error': error.toString(),
    'stack': stack?.toString(),
    'timestamp': timestamp.toIso8601String(),
    'context': context,
    'fatal': fatal,
    'trail': trail.map((b) => b.toJson()).toList(),
  };
}
