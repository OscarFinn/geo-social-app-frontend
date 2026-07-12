/// Exponentially weighted moving average over a stream of samples.
///
/// The first [add] sets [value] directly — there is no seed to average
/// against — every later sample blends in at [alpha] against the running
/// value. Reusable anywhere a noisy per-request measurement (network
/// throughput, server time, ...) needs smoothing before it's trusted.
class Smoothed {
  Smoothed(this.alpha) : assert(alpha > 0 && alpha <= 1);

  /// Weight given to each new sample; closer to 1 tracks recent samples
  /// more closely, closer to 0 smooths harder against history.
  final double alpha;

  double? _value;

  /// The current smoothed value, or `null` if no sample has been added
  /// since construction or the last [reset].
  double? get value => _value;

  void add(double sample) {
    final current = _value;
    _value = current == null ? sample : alpha * sample + (1 - alpha) * current;
  }

  /// Clears back to the unset state, as if no sample had ever been added.
  void reset() => _value = null;
}
