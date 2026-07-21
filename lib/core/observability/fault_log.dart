import 'fault.dart';
import 'fault_sink.dart';

/// Fans a captured error out to every registered [FaultSink] and keeps a
/// bounded ring of recent [Breadcrumb]s to attach as context. A sink that
/// throws is swallowed so every other sink still gets a chance — a logger
/// that can crash the app is worse than no logger.
class FaultLog {
  FaultLog({List<FaultSink> sinks = const [], this.breadcrumbCap = 50})
    : _sinks = List.of(sinks);

  final List<FaultSink> _sinks;

  /// Maximum breadcrumbs retained; the oldest is evicted once exceeded.
  final int breadcrumbCap;
  final _trail = <Breadcrumb>[];

  /// The current breadcrumb ring, oldest first.
  List<Breadcrumb> get trail => List.unmodifiable(_trail);

  void addSink(FaultSink sink) => _sinks.add(sink);

  /// Records a low-frequency event onto the ring, evicting the oldest entry
  /// once [breadcrumbCap] is exceeded.
  void crumb(String category, String message) {
    _trail.add(
      Breadcrumb(
        timestamp: DateTime.now(),
        category: category,
        message: message,
      ),
    );
    if (_trail.length > breadcrumbCap) _trail.removeAt(0);
  }

  /// Builds a [Fault] from [error]/[stack] with the current breadcrumb trail
  /// attached, then sends it to every sink in turn. A sink's exception never
  /// propagates out of this call.
  void report(
    Object error,
    StackTrace? stack, {
    String? context,
    bool fatal = false,
  }) {
    final fault = Fault(
      error: error,
      stack: stack,
      timestamp: DateTime.now(),
      context: context,
      fatal: fatal,
      trail: trail,
    );
    for (final sink in _sinks) {
      try {
        sink.receive(fault);
      } catch (_) {
        // See class doc: a sink must never take the caller down with it.
      }
    }
  }
}

/// Singleton used wherever the app needs to report a fault without
/// threading a [FaultLog] instance through — mirrors [profilingObserver] in
/// `instrumentation.dart`.
final faultLog = FaultLog();
