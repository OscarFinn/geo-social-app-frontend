import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';

import 'hold_adjust_engine.dart';

// ── Presentation defaults ───────────────────────────────────────────────
// Feel/look tunables the owner will iterate on. Each is also a named
// constructor parameter on [HoldAdjustControl] below, so a call site can
// override without touching this file; these are only the production
// defaults.

/// Long-press duration before hold-adjust engages — Flutter's own
/// [kLongPressTimeout], deliberately unchanged so the control's tap-vs-hold
/// split feels like every other long-press in the app.
const Duration kHoldAdjustDefaultHoldThreshold = Duration(milliseconds: 150);

/// Diameter of the square button.
const double kHoldAdjustDefaultButtonSize = 40;

/// Corner radius of the square button.
const double kHoldAdjustDefaultButtonCornerRadius = 8;

/// Height of the rail's own chevron+ribbon+chevron box — excludes the
/// readout/zone-label pills above and below it.
const double kHoldAdjustDefaultRailLength = 160;

/// Width of the rail's own box — pinned to the button's own diameter so the
/// column reads as one continuous strip (owner spec: "width of buttons
/// max"). The readout/zone-label pills are allowed to be wider.
const double kHoldAdjustDefaultRailWidth = kHoldAdjustDefaultButtonSize;

/// Gap between the button and the rail stack it anchors to.
const double kHoldAdjustDefaultRailGap = 12;

/// Gap between the rail and each pill (readout above, zone label below).
const double kHoldAdjustDefaultPillGap = 6;

/// Padding inside the readout/zone-label pills.
const EdgeInsets kHoldAdjustDefaultPillPadding = EdgeInsets.symmetric(
  horizontal: 8,
  vertical: 4,
);

/// Haptic fired the moment a hold engages and the rail appears — physical
/// acknowledgment of the grab. Deliberately stronger than the minor tick's
/// selectionClick, so "you've grabbed it" reads as distinct from "you're
/// moving past bumps".
const HoldAdjustHaptic kHoldAdjustDefaultEngageHaptic = HoldAdjustHaptic.light;

/// Haptic fired on a minor tick crossing — see [HoldAdjustHaptic].
const HoldAdjustHaptic kHoldAdjustDefaultMinorHaptic =
    HoldAdjustHaptic.selection;

/// Haptic fired on a major tick crossing.
const HoldAdjustHaptic kHoldAdjustDefaultMajorHaptic = HoldAdjustHaptic.light;

/// Haptic fired on a hard stop (takes precedence over a coincident major).
const HoldAdjustHaptic kHoldAdjustDefaultHardStopHaptic =
    HoldAdjustHaptic.medium;

/// The closed set of haptic strengths a rung of the tick-crossing ladder can
/// fire — a typed vocabulary over `HapticFeedback`'s own static methods
/// (rather than e.g. a raw `VoidCallback` per rung) so a call site can only
/// ever pick a strength that platform haptics actually distinguish, and so
/// [HoldAdjustControl]'s constructor stays declarative to read.
enum HoldAdjustHaptic { none, selection, light, medium, heavy }

void _fireHaptic(HoldAdjustHaptic haptic) {
  switch (haptic) {
    case HoldAdjustHaptic.none:
      break;
    case HoldAdjustHaptic.selection:
      HapticFeedback.selectionClick();
    case HoldAdjustHaptic.light:
      HapticFeedback.lightImpact();
    case HoldAdjustHaptic.medium:
      HapticFeedback.mediumImpact();
    case HoldAdjustHaptic.heavy:
      HapticFeedback.heavyImpact();
  }
}

/// Which screen edge the button sits on — orients both the precision-pull
/// direction and which side the rail overlay opens on, so either always
/// points toward screen centre (a pull away from centre, off the near
/// screen edge, has no ergonomic "toward the thumb's base" meaning and the
/// rail has nowhere to open but back across the button).
enum HoldAdjustSide { leftEdge, rightEdge }

/// A square hold-adjust button: tap resets (via [onTap]); holding past
/// [holdThreshold] and dragging vertically opens a rail overlay and streams
/// live values through [onValueChanged], pulling toward screen centre (see
/// [side]) across the pinned [HoldAdjustConfig.zones] for stepped precision.
/// See the map feature's wiring (`features/map/ui/map_screen.dart`) for the
/// pitch/compass instances and the full interaction contract.
///
/// Generic and Flutter-only beyond [HoldAdjustEngine] — the future basis for
/// filter dial widgets, not map-specific. [icon] is a plain caller-built
/// widget rather than an `IconData` — this control has no opinion on
/// rotation, colour or any other reactivity the icon might need (e.g. the
/// map's compass needle); the caller owns that entirely.
class HoldAdjustControl extends StatefulWidget {
  const HoldAdjustControl({
    super.key,
    required this.icon,
    required this.onTap,
    required this.onValueChanged,
    required this.valueFormatter,
    this.readoutSizingTemplate,
    this.showReadout = false,
    this.showZoneLabel = false,
    required this.config,
    required this.getStartValue,
    this.side = HoldAdjustSide.rightEdge,
    this.holdThreshold = kHoldAdjustDefaultHoldThreshold,
    this.buttonSize = kHoldAdjustDefaultButtonSize,
    this.buttonCornerRadius = kHoldAdjustDefaultButtonCornerRadius,
    this.railLength = kHoldAdjustDefaultRailLength,
    this.railWidth = kHoldAdjustDefaultRailWidth,
    this.railGap = kHoldAdjustDefaultRailGap,
    this.pillGap = kHoldAdjustDefaultPillGap,
    this.pillPadding = kHoldAdjustDefaultPillPadding,
    this.engageHaptic = kHoldAdjustDefaultEngageHaptic,
    this.minorHaptic = kHoldAdjustDefaultMinorHaptic,
    this.majorHaptic = kHoldAdjustDefaultMajorHaptic,
    this.hardStopHaptic = kHoldAdjustDefaultHardStopHaptic,
  }) : assert(
         !showReadout || readoutSizingTemplate != null,
         'readoutSizingTemplate is required when showReadout is true',
       );

  final Widget icon;

  final VoidCallback onTap;
  final ValueChanged<double> onValueChanged;
  final String Function(double value) valueFormatter;

  /// The widest string the readout is ever expected to format to (e.g.
  /// `'NW 315°'` for the compass, `'60°'` for pitch) — measured once per
  /// build to give the readout pill a fixed width, so it doesn't visibly
  /// resize as the live value's formatted length changes (`'N 0°'` vs
  /// `'NW 315°'`). Doesn't need to be exact, just as wide as the widest real
  /// reading; a narrower live value centres inside it. Required when
  /// [showReadout] is true, unused otherwise.
  final String? readoutSizingTemplate;

  /// Shows the live-value readout pill above the rail while held — off by
  /// default in production (the map itself, plus the compass/pitch glyphs,
  /// are the feedback); a debug/dev aid. Requires [readoutSizingTemplate].
  final bool showReadout;

  /// Shows the precision-zone label pill below the rail while held — off by
  /// default, same rationale as [showReadout].
  final bool showZoneLabel;

  final HoldAdjustConfig config;

  /// Called fresh on every hold-engage to read the live value the drag
  /// should start from (e.g. the camera's current tilt) — never cached
  /// across gestures.
  final double Function() getStartValue;

  /// Which screen edge the button sits on — see [HoldAdjustSide].
  final HoldAdjustSide side;

  final Duration holdThreshold;
  final double buttonSize;
  final double buttonCornerRadius;
  final double railLength;
  final double railWidth;
  final double railGap;
  final double pillGap;
  final EdgeInsets pillPadding;

  /// Fires the moment the hold engages and the rail appears — physical
  /// acknowledgment of the grab, before any drag movement.
  final HoldAdjustHaptic engageHaptic;

  /// Fires on a [TickCrossing.minor] event — production default
  /// [HoldAdjustHaptic.selection], the softest rung.
  final HoldAdjustHaptic minorHaptic;

  /// Fires on a [TickCrossing.major] event (not also [minorHaptic] — the
  /// stronger bump replaces the softer one, a real bump isn't two bumps).
  final HoldAdjustHaptic majorHaptic;

  /// Fires on [HoldAdjustEvent.hitHardStop], taking precedence over
  /// [majorHaptic] on an event where both are true (e.g. pitch's 60° stop,
  /// which sits exactly on a major tick by construction).
  final HoldAdjustHaptic hardStopHaptic;

  @override
  State<HoldAdjustControl> createState() => _HoldAdjustControlState();
}

class _HoldAdjustControlState extends State<HoldAdjustControl> {
  final _railAnchor = LayerLink();
  final _overlayController = OverlayPortalController();
  HoldAdjustEngine? _engine;
  HoldAdjustEvent? _lastEvent;

  // Tap is owned by the button's InkWell (splash feedback on press). Two
  // routes engage the rail — long-press (discovery: hold still until the
  // threshold) and pan (instant: move past touch slop before the
  // threshold, for users who already know the gesture) — and the arena
  // resolves the either-or naturally: whichever recognizer's condition is
  // met first wins, and a quick tap-and-release before either loses both
  // to the InkWell's tap. See hold_adjust_control_test.dart's "either-or
  // engagement" group.
  late final Map<Type, GestureRecognizerFactory> _gestures = {
    LongPressGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(duration: widget.holdThreshold),
          (instance) => instance
            ..onLongPressStart = _handleLongPressStart
            ..onLongPressMoveUpdate = _handleLongPressMoveUpdate
            ..onLongPressEnd = _handleLongPressEndDetails
            ..onLongPressCancel = _handleRelease,
        ),
    PanGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
          PanGestureRecognizer.new,
          (instance) => instance
            ..onStart = _handlePanStart
            ..onUpdate = _handlePanUpdate
            ..onEnd = _handlePanEndDetails
            ..onCancel = _handleRelease,
        ),
  };

  // Set on pan engage, cleared on release — the pan route's own "press
  // point" to measure subsequent movement from. The long-press route needs
  // no equivalent: LongPressMoveUpdateDetails.offsetFromOrigin already
  // reports cumulative-since-press natively.
  Offset? _panOrigin;

  void _handleLongPressStart(LongPressStartDetails details) => _handleEngage();

  void _handlePanStart(DragStartDetails details) {
    // DragStartBehavior.start (the default, left unchanged) reports this
    // position as where the recognizer *won the arena* — i.e. already past
    // touch slop — not the original pointer-down point. Baselining the
    // origin here, not at the down point, is deliberate: it's what makes
    // engaging via a big first movement never count the slop distance
    // itself as part of the emitted value delta (see the "no jump" test).
    _panOrigin = details.globalPosition;
    _handleEngage();
  }

  /// Shared by both engage routes: creates the engine, seeds the rail's
  /// first frame at rest, shows the overlay, and fires the engage haptic.
  /// Guarded so double-engagement is impossible regardless of arena
  /// behaviour — in practice the arena only ever lets one route win for a
  /// given pointer, but this makes that a guarantee, not an assumption.
  void _handleEngage() {
    if (_engine != null) return;
    final engine = HoldAdjustEngine(
      config: widget.config,
      startValue: widget.getStartValue(),
    );
    // Seeds the rail's first frame at rest (zero drag) rather than leaving
    // it briefly blank until the pointer's first move event. Correct for
    // both routes: each defines "zero" as wherever its own origin is set
    // at this exact engage moment (the original press point for long-press,
    // the post-slop start point for pan).
    final atRest = engine.onDrag(Offset.zero);
    setState(() {
      _engine = engine;
      _lastEvent = atRest;
    });
    _overlayController.show();
    // Physical acknowledgment of the grab, before any drag movement, on
    // either engage route.
    _fireHaptic(widget.engageHaptic);
  }

  // A leftEdge button's "toward screen centre" (the ergonomic precision-pull
  // direction) is screen-right — positive raw dx already — while a
  // rightEdge button's is screen-left, so its raw (negative) dx is negated
  // to match the same "positive means toward precision" contract the
  // side-agnostic engine expects (see HoldAdjustEngine.onDrag).
  double _orientedPerpendicular(double rawDx) =>
      widget.side == HoldAdjustSide.leftEdge ? rawDx : -rawDx;

  void _handleLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    // Screen-space dy grows downward; the widget's convention is "drag up
    // increases the value", so it's negated before reaching the engine.
    _applyDrag(
      Offset(
        _orientedPerpendicular(details.offsetFromOrigin.dx),
        -details.offsetFromOrigin.dy,
      ),
    );
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    final origin = _panOrigin;
    if (origin == null) return;
    final relativeToOrigin = details.globalPosition - origin;
    _applyDrag(
      Offset(_orientedPerpendicular(relativeToOrigin.dx), -relativeToOrigin.dy),
    );
  }

  /// Shared by both engage routes' move callbacks — [relativeToOrigin] is
  /// already oriented (dy negated, dx side-oriented) by the caller.
  void _applyDrag(Offset relativeToOrigin) {
    final engine = _engine;
    if (engine == null) return;
    final event = engine.onDrag(relativeToOrigin);
    // The ribbon ticks ARE the haptic bumps — but a hard stop always wins
    // outright: pitch's 60° stop sits exactly on a major tick by
    // construction, and a real bump isn't two bumps, so the stop's haptic
    // suppresses the major's on that one event rather than firing both.
    if (event.hitHardStop) {
      _fireHaptic(widget.hardStopHaptic);
    } else if (event.tickCrossing == TickCrossing.major) {
      _fireHaptic(widget.majorHaptic);
    } else if (event.tickCrossing == TickCrossing.minor) {
      _fireHaptic(widget.minorHaptic);
    }
    widget.onValueChanged(event.value);
    setState(() => _lastEvent = event);
  }

  void _handleLongPressEndDetails(LongPressEndDetails details) =>
      _handleRelease();

  void _handlePanEndDetails(DragEndDetails details) => _handleRelease();

  /// Shared by both engage routes' end/cancel callbacks.
  void _handleRelease() {
    _panOrigin = null;
    _overlayController.hide();
    setState(() {
      _engine = null;
      _lastEvent = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final mirrored = widget.side == HoldAdjustSide.leftEdge;
    return CompositedTransformTarget(
      link: _railAnchor,
      child: OverlayPortal(
        controller: _overlayController,
        // Overlay gives a non-positioned entry tight fullscreen constraints;
        // Align (wrapping the follower, not wrapped by it — see
        // hold_adjust_control_test.dart's "not fullscreen" pin) absorbs
        // that tight constraint itself while loosening it for its child, so
        // the follower's own size — which the FollowerLayer's
        // targetAnchor/followerAnchor maths is computed against — ends up
        // matching the rail stack's real size rather than the screen's.
        overlayChildBuilder: (context) => Align(
          child: CompositedTransformFollower(
            link: _railAnchor,
            showWhenUnlinked: false,
            // A leftEdge button opens its rail to the right (toward screen
            // centre); rightEdge opens it to the left, as before — the
            // three anchor knobs all flip together.
            targetAnchor: mirrored
                ? Alignment.centerRight
                : Alignment.centerLeft,
            followerAnchor: mirrored
                ? Alignment.centerLeft
                : Alignment.centerRight,
            offset: Offset(mirrored ? widget.railGap : -widget.railGap, 0),
            child: _lastEvent == null
                ? const SizedBox.shrink()
                : _HoldAdjustRailStack(
                    event: _lastEvent!,
                    formatter: widget.valueFormatter,
                    readoutSizingTemplate: widget.readoutSizingTemplate,
                    showReadout: widget.showReadout,
                    showZoneLabel: widget.showZoneLabel,
                    length: widget.railLength,
                    width: widget.railWidth,
                    pillGap: widget.pillGap,
                    pillPadding: widget.pillPadding,
                    range: widget.config.range,
                    baseSensitivity: widget.config.baseSensitivity,
                    minorTickValue: widget.config.minorTickValue,
                    majorTickValue: widget.config.majorTickValue,
                  ),
          ),
        ),
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: _gestures,
          child: _HoldAdjustButton(
            icon: widget.icon,
            size: widget.buttonSize,
            cornerRadius: widget.buttonCornerRadius,
            engaged: _engine != null,
            onTap: widget.onTap,
          ),
        ),
      ),
    );
  }
}

class _HoldAdjustButton extends StatelessWidget {
  const _HoldAdjustButton({
    required this.icon,
    required this.size,
    required this.cornerRadius,
    required this.engaged,
    required this.onTap,
  });

  final Widget icon;
  final double size;
  final double cornerRadius;
  final bool engaged;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final borderRadius = BorderRadius.circular(cornerRadius);
    return Material(
      // Engaged matches the rail's surface rather than tinting to primary —
      // a primary-coloured glyph (the pitch icon) would vanish against it.
      color: engaged ? scheme.surface : scheme.primaryContainer,
      shape: RoundedRectangleBorder(borderRadius: borderRadius),
      clipBehavior: Clip.antiAlias,
      elevation: 4,
      child: InkWell(
        onTap: onTap,
        borderRadius: borderRadius,
        child: SizedBox(
          width: size,
          height: size,
          child: Center(child: icon),
        ),
      ),
    );
  }
}

/// The overlay's full assembly: the narrow chevron+ribbon+chevron rail (the
/// one keyed `hold-adjust-rail`, sized exactly [width] x [length]), plus —
/// when [showReadout]/[showZoneLabel] opt them in — the readout pill above
/// and the zone-label pill below. Both pills are debug/dev aids, off by
/// default; production shows the bare rail.
///
/// The outer [SizedBox] pins this whole stack's reported width to the
/// rail's own [width], with each pill wrapped in an [OverflowBox] so it can
/// still be wider than that (a readout like "NW 315°" doesn't fit in 40px)
/// without feeding its width back into the stack's reported size. This is
/// what fixes the anchoring bug: [_HoldAdjustControlState.build]'s
/// `CompositedTransformFollower` computes `targetAnchor`/`followerAnchor`
/// from *this widget's own reported size* — before the fix, that was a
/// `Column`'s natural width (whichever child was widest, i.e. the pill),
/// so two controls with differently-sized pills anchored their rails at
/// different offsets from their buttons even with identical [width]/
/// [railGap]. Now the reported size is always exactly [width], so the
/// anchor point — and therefore the rail's offset from the button — is
/// identical regardless of any pill's content.
class _HoldAdjustRailStack extends StatelessWidget {
  const _HoldAdjustRailStack({
    required this.event,
    required this.formatter,
    this.readoutSizingTemplate,
    required this.showReadout,
    required this.showZoneLabel,
    required this.length,
    required this.width,
    required this.pillGap,
    required this.pillPadding,
    required this.range,
    required this.baseSensitivity,
    required this.minorTickValue,
    required this.majorTickValue,
  });

  final HoldAdjustEvent event;
  final String Function(double) formatter;
  final String? readoutSizingTemplate;
  final bool showReadout;
  final bool showZoneLabel;
  final double length;
  final double width;
  final double pillGap;
  final EdgeInsets pillPadding;
  final HoldAdjustRange range;
  final double baseSensitivity;
  final double minorTickValue;
  final double majorTickValue;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final readoutStyle = textTheme.labelSmall;

    Widget? readoutPill;
    if (showReadout) {
      // Measured from the sizing template, not the live value, so the
      // pill's own width never moves as the formatted text's length
      // changes.
      final readoutWidth = _measureTextWidth(
        readoutSizingTemplate!,
        readoutStyle,
        Directionality.of(context),
      );
      readoutPill = _HoldAdjustPill(
        key: const Key('hold-adjust-readout-pill'),
        padding: pillPadding,
        child: SizedBox(
          width: readoutWidth,
          child: Center(
            child: Text(
              formatter(event.value),
              key: const Key('hold-adjust-readout'),
              style: readoutStyle,
            ),
          ),
        ),
      );
    }

    return SizedBox(
      width: width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (readoutPill != null) ...[
            // deferToChild (not the default max) sizes this OverflowBox to
            // its actual (finite) child instead of the incoming
            // constraints' biggest — which, under the Align/
            // CompositedTransformFollower chain above, has unbounded
            // height and would otherwise report an infinite-height size
            // here, producing a NaN alignment offset.
            OverflowBox(
              minWidth: 0,
              maxWidth: double.infinity,
              fit: OverflowBoxFit.deferToChild,
              child: readoutPill,
            ),
            SizedBox(height: pillGap),
          ],
          _HoldAdjustRail(
            event: event,
            length: length,
            width: width,
            range: range,
            baseSensitivity: baseSensitivity,
            minorTickValue: minorTickValue,
            majorTickValue: majorTickValue,
          ),
          if (showZoneLabel) ...[
            SizedBox(height: pillGap),
            OverflowBox(
              minWidth: 0,
              maxWidth: double.infinity,
              fit: OverflowBoxFit.deferToChild,
              child: _HoldAdjustPill(
                padding: pillPadding,
                child: Text(
                  event.zone.label,
                  key: const Key('hold-adjust-zone-label'),
                  style: textTheme.labelSmall,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

double _measureTextWidth(
  String text,
  TextStyle? style,
  TextDirection direction,
) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: direction,
  )..layout();
  return painter.width;
}

/// A small rounded surface for the readout/zone-label text — same Material
/// styling as the rail itself, just its own stadium shape so it always
/// reads as a pill regardless of its content's width.
class _HoldAdjustPill extends StatelessWidget {
  const _HoldAdjustPill({
    super.key,
    required this.padding,
    required this.child,
  });

  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      elevation: 6,
      shape: const StadiumBorder(),
      child: Padding(padding: padding, child: child),
    );
  }
}

class _HoldAdjustRail extends StatelessWidget {
  const _HoldAdjustRail({
    required this.event,
    required this.length,
    required this.width,
    required this.range,
    required this.baseSensitivity,
    required this.minorTickValue,
    required this.majorTickValue,
  });

  final HoldAdjustEvent event;
  final double length;
  final double width;
  final HoldAdjustRange range;
  final double baseSensitivity;
  final double minorTickValue;
  final double majorTickValue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: const Key('hold-adjust-rail'),
      color: scheme.surface,
      elevation: 6,
      borderRadius: BorderRadius.circular(width / 2),
      child: SizedBox(
        width: width,
        height: length,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Icon(
                Icons.keyboard_arrow_up,
                color: scheme.onSurfaceVariant,
              ),
            ),
            Expanded(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _TickRibbonPainter(
                        value: event.value,
                        baseSensitivity: baseSensitivity,
                        minorTickValue: minorTickValue,
                        majorTickValue: majorTickValue,
                        range: range,
                        tickColor: scheme.onSurfaceVariant,
                        endStopColor: scheme.primary,
                      ),
                    ),
                  ),
                  Container(
                    height: 2,
                    width: width * 0.6,
                    color: scheme.primary,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Icon(
                Icons.keyboard_arrow_down,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Draws ticks per [ribbonLayoutFor] — anchored to absolute multiples of
/// [minorTickValue]/[majorTickValue], mapped to pixels via
/// [baseSensitivity], suppressed beyond a [ClampedRange]'s bounds — plus,
/// for a [ClampedRange], a full-rail end-stop line (heavier than a major
/// tick) at each bound currently in view. An [UnboundedRange] never draws
/// end stops.
class _TickRibbonPainter extends CustomPainter {
  const _TickRibbonPainter({
    required this.value,
    required this.baseSensitivity,
    required this.minorTickValue,
    required this.majorTickValue,
    required this.range,
    required this.tickColor,
    required this.endStopColor,
  });

  final double value;
  final double baseSensitivity;
  final double minorTickValue;
  final double majorTickValue;
  final HoldAdjustRange range;
  final Color tickColor;
  final Color endStopColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (minorTickValue <= 0) return;
    final layout = ribbonLayoutFor(
      value: value,
      baseSensitivity: baseSensitivity,
      minorTickValue: minorTickValue,
      majorTickValue: majorTickValue,
      centreY: size.height / 2,
      extentPx: size.height,
      range: range,
    );

    final tickPaint = Paint()
      ..color = tickColor
      ..strokeWidth = 1.5;
    for (final tick in layout.ticks) {
      final halfLength = tick.isMajor ? size.width * 0.35 : size.width * 0.18;
      canvas.drawLine(
        Offset(size.width / 2 - halfLength, tick.y),
        Offset(size.width / 2 + halfLength, tick.y),
        tickPaint,
      );
    }

    final endStopPaint = Paint()
      ..color = endStopColor
      ..strokeWidth = 3.0;
    for (final y in layout.endStops) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), endStopPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _TickRibbonPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.baseSensitivity != baseSensitivity ||
      oldDelegate.minorTickValue != minorTickValue ||
      oldDelegate.majorTickValue != majorTickValue ||
      oldDelegate.range != range ||
      oldDelegate.tickColor != tickColor ||
      oldDelegate.endStopColor != endStopColor;
}
