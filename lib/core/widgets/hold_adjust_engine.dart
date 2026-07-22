import 'dart:math' as math;
import 'dart:ui' show Offset;

/// One stepped-sensitivity zone, selected by perpendicular pull distance
/// from the press point, oriented toward the thumb's base — the "pull for
/// precision" scrubber behaviour. [thresholdPx] is the pull distance at
/// which this zone begins; the active zone is the one with the greatest
/// [thresholdPx] not exceeding the current pull. [label] is shown on the
/// rail while the zone is active.
class HoldAdjustZone {
  const HoldAdjustZone({
    required this.thresholdPx,
    required this.multiplier,
    required this.label,
  });

  final double thresholdPx;

  /// Scales [HoldAdjustConfig.baseSensitivity] while this zone is active.
  final double multiplier;

  final String label;
}

/// How a [HoldAdjustEngine]'s value is bounded.
sealed class HoldAdjustRange {
  const HoldAdjustRange();
}

/// Hard-clamps the value to [min]..[max]; a drag that pushes past either
/// edge pins the value there and fires one hard-stop event (see
/// [HoldAdjustEvent.hitHardStop]) rather than repeating on every subsequent
/// event while the drag stays pinned.
class ClampedRange extends HoldAdjustRange {
  const ClampedRange(this.min, this.max);
  final double min;
  final double max;
}

/// No clamping — the value accumulates without limit in either direction
/// (e.g. bearing, which keeps spinning past a full turn). Pair with
/// [wrapDegrees] to normalise for display or for a camera write that expects
/// 0-360.
class UnboundedRange extends HoldAdjustRange {
  const UnboundedRange();
}

/// Tunable config for one [HoldAdjustEngine] instance. Production values are
/// supplied by the call site, not defaulted here.
class HoldAdjustConfig {
  HoldAdjustConfig({
    required this.baseSensitivity,
    required this.zones,
    required this.range,
    required this.minorTickValue,
    required this.majorTickValue,
  }) : assert(zones.isNotEmpty, 'at least one zone is required'),
       assert(
         zones.isEmpty || zones.first.thresholdPx == 0,
         'the first zone must start at thresholdPx 0 so a zone is always '
         'selected',
       ),
       assert(
         _isIntegerMultiple(majorTickValue, minorTickValue),
         'majorTickValue must be an integer multiple of minorTickValue',
       );

  /// Value-units of change per logical pixel of vertical drag, at the first
  /// (1x) zone. A finer zone scales this down via [HoldAdjustZone.multiplier].
  final double baseSensitivity;

  /// Stepped precision zones, ascending by [HoldAdjustZone.thresholdPx]. The
  /// first entry's threshold must be 0 so a zone is always selected.
  final List<HoldAdjustZone> zones;

  final HoldAdjustRange range;

  /// Value interval between minor ribbon ticks. Ticks sit at absolute
  /// multiples of this value (0, ±minorTickValue, …); crossing one reports
  /// [TickCrossing.minor].
  final double minorTickValue;

  /// Value interval between major ribbon ticks — the longer-line style,
  /// reporting [TickCrossing.major]. Must be an integer multiple of
  /// [minorTickValue]; majorness is decided by integer index math on the minor
  /// grid rather than float modulo on the value.
  final double majorTickValue;
}

bool _isIntegerMultiple(double a, double b) {
  final ratio = a / b;
  return (ratio - ratio.roundToDouble()).abs() < 1e-9;
}

/// Strongest tick a single [HoldAdjustEngine.onDrag] event crossed, ordered
/// weakest to strongest.
enum TickCrossing { none, minor, major }

/// What one [HoldAdjustEngine.onDrag] event produced — read by the widget to
/// drive the rail's live readout and decide whether to fire haptics.
class HoldAdjustEvent {
  const HoldAdjustEvent({
    required this.value,
    required this.zone,
    required this.pullPx,
    required this.zoneChanged,
    required this.hitHardStop,
    required this.tickCrossing,
  });

  final double value;
  final HoldAdjustZone zone;

  /// The oriented perpendicular pull [zone] was selected from, in logical
  /// pixels. Negative when the drag went away from the precision direction.
  final double pullPx;

  /// True on the one event the active zone changed.
  final bool zoneChanged;

  /// True on the one event a [ClampedRange] edge is newly hit, staying false
  /// while the drag remains pinned there. Can coincide with a
  /// [TickCrossing.major] when a stop sits on a major tick.
  final bool hitHardStop;

  /// The strongest tick the needle crossed this event, or [TickCrossing.none]
  /// if it stayed within one minor band. An event spanning several ticks
  /// reports a single crossing.
  final TickCrossing tickCrossing;
}

/// Pure, widget-free hold-adjust interaction: turns pointer positions relative
/// to the press point (via [onDrag]) into a value, given a base sensitivity
/// and stepped precision zones selected by pull distance.
///
/// Integrates per-event
/// (`value += eventDy * baseSensitivity * zone.multiplier`, over the step
/// since the last call), so entering a finer zone changes the rate of
/// subsequent movement only and the value never jumps on a zone boundary.
///
/// One instance is scoped to a single hold gesture: construct on engage with
/// the live value of whatever it controls, discard on release.
class HoldAdjustEngine {
  HoldAdjustEngine({required this.config, required double startValue})
    : _value = startValue,
      _zone = _zoneFor(config.zones, 0),
      _lastMinorIndex = _tickIndexFor(startValue, config.minorTickValue),
      _lastMajorIndex = _tickIndexFor(startValue, config.majorTickValue);

  final HoldAdjustConfig config;

  double _value;
  double _lastDy = 0;
  HoldAdjustZone _zone;
  bool _pinnedAtMin = false;
  bool _pinnedAtMax = false;
  // Baselined from startValue so a hold engaging mid-range doesn't report a
  // crossing on its first event.
  int _lastMinorIndex;
  int _lastMajorIndex;

  double get value => _value;
  HoldAdjustZone get zone => _zone;

  /// Applies one drag event. [relativeToPress] is the pointer's offset from
  /// the press point with both axes pre-oriented by the caller; the engine
  /// has no notion of screen edges or handedness:
  /// - `dy` positive moves toward increasing value.
  /// - `dx` positive pulls toward the precision direction. A non-positive
  ///   `dx` resolves to the base zone.
  HoldAdjustEvent onDrag(Offset relativeToPress) {
    final eventDy = relativeToPress.dy - _lastDy;
    _lastDy = relativeToPress.dy;

    final newZone = _zoneFor(config.zones, relativeToPress.dx);
    final zoneChanged = !identical(newZone, _zone);
    _zone = newZone;

    final delta = eventDy * config.baseSensitivity * newZone.multiplier;
    final unclamped = _value + delta;

    var hitHardStop = false;
    final range = config.range;
    if (range is ClampedRange) {
      final pastMin = unclamped < range.min;
      final pastMax = unclamped > range.max;
      hitHardStop = (pastMin && !_pinnedAtMin) || (pastMax && !_pinnedAtMax);
      _pinnedAtMin = pastMin;
      _pinnedAtMax = pastMax;
      _value = unclamped.clamp(range.min, range.max);
    } else {
      _value = unclamped;
    }

    // Major crossings are tracked on their own index rather than inferred from
    // the minor index's alignment, which misses downward crossings that pass a
    // major without landing on its aligned minor.
    final newMinorIndex = _tickIndexFor(_value, config.minorTickValue);
    final newMajorIndex = _tickIndexFor(_value, config.majorTickValue);
    final crossedMinor = newMinorIndex != _lastMinorIndex;
    final crossedMajor = newMajorIndex != _lastMajorIndex;
    _lastMinorIndex = newMinorIndex;
    _lastMajorIndex = newMajorIndex;
    final tickCrossing = crossedMajor
        ? TickCrossing.major
        : (crossedMinor ? TickCrossing.minor : TickCrossing.none);

    return HoldAdjustEvent(
      value: _value,
      zone: _zone,
      pullPx: relativeToPress.dx,
      zoneChanged: zoneChanged,
      hitHardStop: hitHardStop,
      tickCrossing: tickCrossing,
    );
  }
}

int _tickIndexFor(double value, double tickValue) =>
    (value / tickValue).floor();

HoldAdjustZone _zoneFor(List<HoldAdjustZone> zones, double perpendicularPx) {
  var selected = zones.first;
  for (final z in zones) {
    if (perpendicularPx >= z.thresholdPx) selected = z;
  }
  return selected;
}

/// Normalises an unbounded value into 0-360. Exact for negative inputs
/// (`wrapDegrees(-10) == 350`), since Dart's `%` on doubles floors toward the
/// divisor's sign.
double wrapDegrees(double value) => value % 360;

/// One ribbon tick's paint position, anchored to an absolute [value] multiple
/// of `minorTickValue`, so a given mark always lands in the same place
/// regardless of where the drag began.
class RibbonTick {
  const RibbonTick({
    required this.value,
    required this.y,
    required this.isMajor,
  });
  final double value;
  final double y;
  final bool isMajor;
}

/// Ribbon geometry for one paint frame, as produced by [ribbonLayoutFor].
class RibbonLayout {
  const RibbonLayout({required this.ticks, required this.endStops});

  /// Ordinary ticks within the visible extent. Under a [ClampedRange], ticks
  /// outside the range are omitted.
  final List<RibbonTick> ticks;

  /// End-stop line positions within the visible extent: always empty for
  /// [UnboundedRange], 0-2 entries for a [ClampedRange].
  final List<double> endStops;
}

/// Maps a value [v] to its ribbon y-position, given the ribbon's live [value]
/// sitting at [centreY] (the fixed needle). Resolves both ordinary ticks and
/// [ClampedRange] end stops, so equal values share a line.
double _yForValue({
  required double v,
  required double value,
  required double baseSensitivity,
  required double centreY,
}) => centreY + (value - v) / baseSensitivity;

/// Builds one paint frame's geometry: minor ticks at every absolute multiple
/// of [minorTickValue] (flagged [RibbonTick.isMajor] on multiples of
/// [majorTickValue]), mapped to pixels via [baseSensitivity] around the fixed
/// needle at [centreY], plus a [ClampedRange]'s end stops. Stroke widths and
/// colours are the painter's business.
///
/// Ticks are anchored in absolute value space, so a drag beginning at pitch
/// 13° puts the needle between the fixed 10° and 15° ticks. Minor tick pixel
/// spacing is derived as `minorTickValue / baseSensitivity` rather than being
/// its own knob.
RibbonLayout ribbonLayoutFor({
  required double value,
  required double baseSensitivity,
  required double minorTickValue,
  required double majorTickValue,
  required double centreY,
  required double extentPx,
  required HoldAdjustRange range,
}) {
  final majorEveryNMinors = (majorTickValue / minorTickValue).round();

  double yForIndex(int k) => _yForValue(
    v: k * minorTickValue,
    value: value,
    baseSensitivity: baseSensitivity,
    centreY: centreY,
  );

  // Inverse of yForIndex: which k lands at a given y.
  double kForY(double y) =>
      (value - (y - centreY) * baseSensitivity) / minorTickValue;

  // The edge k values are min/maxed rather than assumed ascending, since the
  // sign of the mapping's slope isn't pinned by this function's contract.
  final kAtTop = kForY(0);
  final kAtBottom = kForY(extentPx);
  final kLow = math.min(kAtTop, kAtBottom).floor() - 1;
  final kHigh = math.max(kAtTop, kAtBottom).ceil() + 1;

  final ticks = <RibbonTick>[];
  for (var k = kLow; k <= kHigh; k++) {
    final tickValue = k * minorTickValue;
    if (range is ClampedRange &&
        (tickValue < range.min || tickValue > range.max)) {
      continue;
    }
    final y = yForIndex(k);
    if (y < 0 || y > extentPx) continue;
    ticks.add(
      RibbonTick(value: tickValue, y: y, isMajor: k % majorEveryNMinors == 0),
    );
  }

  final endStops = <double>[];
  if (range is ClampedRange) {
    for (final bound in [range.min, range.max]) {
      final y = _yForValue(
        v: bound,
        value: value,
        baseSensitivity: baseSensitivity,
        centreY: centreY,
      );
      if (y >= 0 && y <= extentPx) endStops.add(y);
    }
  }

  return RibbonLayout(ticks: ticks, endStops: endStops);
}
