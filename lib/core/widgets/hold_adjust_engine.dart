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

/// Tunable config for one [HoldAdjustEngine] instance. Every field is a
/// production-default-carrying constructor parameter at the call site (see
/// `features/map/ui/map_screen.dart`), so retuning feel never touches this
/// file or the widget.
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

  /// Value interval between minor ribbon ticks — e.g. 5.0 for pitch degrees,
  /// 15.0 for bearing degrees. Ticks are anchored to absolute multiples of
  /// this value (0, ±minorTickValue, ±2*minorTickValue, …), not to wherever
  /// the current hold happened to start, and each one crossed is a
  /// `TickCrossing.minor` haptic (see [HoldAdjustEvent.tickCrossing]).
  final double minorTickValue;

  /// Value interval between major ribbon ticks (the longer-line style, a
  /// stronger `TickCrossing.major` haptic) — e.g. 20.0 for pitch (so the
  /// majors land on 0/20/40/60, the same points as the hard stops), 45.0 for
  /// bearing (so the majors are the compass points). Must be an integer
  /// multiple of [minorTickValue]: majorness is decided by integer index
  /// math on the minor grid (`round(v / minorTickValue) % (majorTickValue /
  /// minorTickValue) == 0`), never by floating-point modulo on the raw
  /// value, so it stays exact regardless of float drift.
  final double majorTickValue;
}

bool _isIntegerMultiple(double a, double b) {
  final ratio = a / b;
  return (ratio - ratio.roundToDouble()).abs() < 1e-9;
}

/// Strongest tick crossing a single [HoldAdjustEngine.onDrag] event
/// produced — see [HoldAdjustEvent.tickCrossing]. Ordered weakest to
/// strongest so `crossing.index` can be compared if ever useful.
enum TickCrossing { none, minor, major }

/// What one [HoldAdjustEngine.onDrag] event produced — read by the widget to
/// drive the rail's live readout and decide whether to fire haptics.
class HoldAdjustEvent {
  const HoldAdjustEvent({
    required this.value,
    required this.zone,
    required this.zoneChanged,
    required this.hitHardStop,
    required this.tickCrossing,
  });

  final double value;
  final HoldAdjustZone zone;

  /// True the one event the active zone changed. Zone changes are shown via
  /// the rail's zone label only — no haptic fires on this.
  final bool zoneChanged;

  /// True the one event a [ClampedRange] edge was newly hit — fire
  /// `HapticFeedback.heavyImpact()` on this, not on every event the drag
  /// stays pinned there. Can coincide with [tickCrossing] being
  /// [TickCrossing.major] when a stop sits on a major tick (pitch's 60° by
  /// construction) — the widget gives the stop's haptic precedence over the
  /// tick's on that one event, rather than firing both.
  final bool hitHardStop;

  /// The strongest tick the ribbon's needle crossed this event —
  /// [TickCrossing.none] if it stayed within the same minor band. A single
  /// event that jumps across several ticks still reports one crossing (the
  /// strongest among them: a major among several minors reports major, not
  /// minor), not a burst; crossing the same boundary again later (forward or
  /// back) reports again.
  final TickCrossing tickCrossing;
}

/// Pure, widget-free hold-adjust interaction. Consumes a stream of pointer
/// positions relative to the press point (via [onDrag]) and turns them into
/// a value, given a base sensitivity and stepped precision zones selected by
/// horizontal pull distance. No Flutter imports beyond [Offset].
///
/// Integrates per-event — `value += eventDy * baseSensitivity *
/// zone.multiplier`, where `eventDy` is the incremental step since the last
/// call, not the cumulative offset since press — rather than rescaling the
/// accumulated total when the zone changes. So entering a finer zone changes
/// the rate of *subsequent* movement only: the value never jumps on a zone
/// boundary crossing.
///
/// One instance is scoped to a single hold gesture — construct a fresh
/// engine on hold-engage (with the value read live from whatever it
/// controls) and discard it on release.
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
  // Baselined from startValue (not assumed 0) so a hold that engages
  // mid-range doesn't cross on its first event just for sitting in whatever
  // tick band startValue already occupies.
  int _lastMinorIndex;
  int _lastMajorIndex;

  double get value => _value;
  HoldAdjustZone get zone => _zone;

  /// Applies one drag event. [relativeToPress] is the pointer's current
  /// offset from the press point, both axes pre-oriented by the caller — the
  /// engine itself has no notion of screen edges or handedness:
  /// - `dy` positive means the pointer has moved toward increasing value
  ///   (e.g. negate a screen-space dy so "drag up" increases the value).
  /// - `dx` positive means the pointer has pulled toward the precision
  ///   direction (e.g. negate a screen-space dx for a button whose "pull
  ///   toward the thumb's base" direction is screen-left). A non-positive
  ///   `dx` — pulling the *other* way, which has no precision meaning —
  ///   resolves to the base (least-precise) zone rather than also scaling
  ///   with distance, since [_zoneFor] only matches zones at or below a
  ///   non-negative threshold.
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

    // Two independent index trackers (not one derived from the other) —
    // crossing a major always implies crossing a minor (majorTickValue is a
    // multiple of minorTickValue), but the reverse direction of that
    // derivation doesn't hold for a *downward* crossing that passes through
    // a major without landing exactly on its aligned minor index, so major
    // crossing is tracked independently rather than inferred from the minor
    // index's alignment.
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

/// Normalises an unbounded value (e.g. a bearing that has spun past a full
/// turn, in either direction) into 0-360 for display or for a camera write
/// that expects a plain compass bearing. Dart's `%` on doubles already
/// floors toward the divisor's sign, so this is exact for negative inputs
/// too (`wrapDegrees(-10) == 350`).
double wrapDegrees(double value) => value % 360;

/// One ribbon tick's paint position, anchored to an absolute [value]
/// multiple of `minorTickValue` — not to wherever the hold happened to
/// start, so the same physical mark (e.g. pitch's 15°) always lands in the
/// same place regardless of where the drag began.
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

/// Pure ribbon geometry for one paint frame — everything [ribbonLayoutFor]
/// derives from an engine's live state, with no Flutter painting types.
class RibbonLayout {
  const RibbonLayout({required this.ticks, required this.endStops});

  /// Ordinary ticks currently within the visible extent. For a
  /// [ClampedRange], a tick whose value falls outside the range is omitted
  /// rather than drawn past the bound.
  final List<RibbonTick> ticks;

  /// Hard end-stop line positions currently within the visible extent —
  /// always empty for [UnboundedRange]. 0, 1 or 2 entries for a
  /// [ClampedRange] depending on how much of it is in view.
  final List<double> endStops;
}

/// Maps a value [v] to its ribbon y-position, given the ribbon's live
/// [value] sitting at [centreY] (the fixed needle). The same formula
/// resolves both ordinary ticks (at multiples of a tick value) and
/// [ClampedRange] end stops (at the range's bounds) — same value, same line.
double _yForValue({
  required double v,
  required double value,
  required double baseSensitivity,
  required double centreY,
}) => centreY + (value - v) / baseSensitivity;

/// Ribbon geometry for one paint frame: minor ticks at every absolute
/// multiple of [minorTickValue] (flagged [RibbonTick.isMajor] at every
/// multiple of [majorTickValue] too), mapped to pixels via [baseSensitivity]
/// around the fixed needle at [centreY] — plus, for a [ClampedRange], the
/// [range]'s end-stop line positions and the suppression of any tick whose
/// value falls outside it. Pure geometry; the painter consuming this decides
/// stroke widths and colours.
///
/// Ticks are anchored to absolute value space, not to wherever the drag
/// started — a drag beginning at pitch 13° shows the needle sitting between
/// the fixed 10° and 15° ticks, not at some arbitrary zero. [pixelsPerTick]
/// for the minor grid is derived (`minorTickValue / baseSensitivity`)
/// instead of being its own knob, so tick pixel spacing is never allowed to
/// drift out of sync with what a tick actually represents.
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

  // Inverts yForIndex to find which k lands at a given y — solving
  // y = centreY + (value - k*minorTickValue) / baseSensitivity for k.
  double kForY(double y) =>
      (value - (y - centreY) * baseSensitivity) / minorTickValue;

  // Solves for the k at each visible edge directly rather than walking an
  // unbounded loop; the two are sorted (not assumed ascending) since the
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
