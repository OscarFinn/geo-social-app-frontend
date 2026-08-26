import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';

import 'package:geo_social/core/widgets/hold_adjust_engine.dart';

/// Long-press duration before hold-adjust engages.
const Duration kHoldAdjustDefaultHoldThreshold = Duration(milliseconds: 300);

/// Diameter of the square button.
const double kHoldAdjustDefaultButtonSize = 40;

/// Corner radius of the square button.
const double kHoldAdjustDefaultButtonCornerRadius = 8;

/// Height of the rail's own chevron+ribbon+chevron box — excludes the
/// readout/zone-label pills above and below it.
const double kHoldAdjustDefaultRailLength = 160;

/// Width of the rail's own box, pinned to the button width so the column reads
/// as one continuous strip. The pills may be wider.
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

/// Haptic fired when a hold engages and the rail appears. Stronger than the
/// minor tick's, so the grab reads as distinct from movement past bumps.
const HoldAdjustHaptic kHoldAdjustDefaultEngageHaptic = HoldAdjustHaptic.light;

/// Haptic fired on a minor tick crossing.
const HoldAdjustHaptic kHoldAdjustDefaultMinorHaptic =
    HoldAdjustHaptic.selection;

/// Haptic fired on a major tick crossing.
const HoldAdjustHaptic kHoldAdjustDefaultMajorHaptic = HoldAdjustHaptic.light;

/// Haptic fired on a hard stop (takes precedence over a coincident major).
const HoldAdjustHaptic kHoldAdjustDefaultHardStopHaptic =
    HoldAdjustHaptic.medium;

/// The haptic strengths a hold-adjust event can fire: a closed vocabulary over
/// the `HapticFeedback` calls the platform actually distinguishes.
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

/// Which screen edge the button sits on. Orients the precision-pull direction
/// and the side the rail overlay opens on, both toward screen centre.
enum HoldAdjustSide { leftEdge, rightEdge }

/// A square hold-adjust button: tap resets (via [onTap]); holding past
/// [holdThreshold] and dragging vertically opens a rail overlay and streams
/// live values through [onValueChanged], pulling toward screen centre (see
/// [side]) across [HoldAdjustConfig.zones] for stepped precision.
///
/// [icon] is a plain caller-built widget; the caller owns its rotation, colour
/// and any other reactivity.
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
    this.onHoldBegin,
    this.onHoldEnd,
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

  /// A string at least as wide as the widest reading the readout can format
  /// (e.g. `'NW 315°'`), measured once per build to fix the pill's width so it
  /// doesn't resize with the live value. Narrower values centre inside it.
  /// Required when [showReadout] is true, unused otherwise.
  final String? readoutSizingTemplate;

  /// Shows the live-value readout pill above the rail while held. A dev aid,
  /// off by default. Requires [readoutSizingTemplate].
  final bool showReadout;

  /// Shows the precision-zone label pill below the rail while held. A dev aid,
  /// off by default.
  final bool showZoneLabel;

  final HoldAdjustConfig config;

  /// Called on every hold-engage to read the live value the drag starts from;
  /// the result is never cached across gestures.
  final double Function() getStartValue;

  /// Called once when the hold engages — finger-down past [holdThreshold] or
  /// past pan slop — before [onValueChanged] first fires. Null by default, so
  /// an existing caller that doesn't pass it sees no behaviour change.
  final VoidCallback? onHoldBegin;

  /// Called once when the hold ends (release or cancel), paired 1:1 with the
  /// [onHoldBegin] call that preceded it. Null by default.
  final VoidCallback? onHoldEnd;

  /// Which screen edge the button sits on.
  final HoldAdjustSide side;

  final Duration holdThreshold;
  final double buttonSize;
  final double buttonCornerRadius;
  final double railLength;
  final double railWidth;
  final double railGap;
  final double pillGap;
  final EdgeInsets pillPadding;

  /// Fires when the hold engages, before any drag movement.
  final HoldAdjustHaptic engageHaptic;

  /// Fires on a [TickCrossing.minor] event.
  final HoldAdjustHaptic minorHaptic;

  /// Fires on a [TickCrossing.major] event, replacing [minorHaptic] rather
  /// than firing alongside it.
  final HoldAdjustHaptic majorHaptic;

  /// Fires on [HoldAdjustEvent.hitHardStop], taking precedence over
  /// [majorHaptic] when both are true on one event.
  final HoldAdjustHaptic hardStopHaptic;

  @override
  State<HoldAdjustControl> createState() => _HoldAdjustControlState();
}

class _HoldAdjustControlState extends State<HoldAdjustControl> {
  final _railAnchor = LayerLink();
  final _overlayController = OverlayPortalController();
  HoldAdjustEngine? _engine;
  HoldAdjustEvent? _lastEvent;

  // Tap stays with the button's InkWell. Two routes engage the rail:
  // long-press (hold still past the threshold) and pan (move past touch slop
  // before it). The arena resolves the either-or — first condition met wins,
  // and a quick tap-and-release loses both to the InkWell.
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

  // The pan route's press point, set on engage and cleared on release. The
  // long-press route needs no equivalent — its
  // LongPressMoveUpdateDetails.offsetFromOrigin is already cumulative.
  Offset? _panOrigin;

  void _handleLongPressStart(LongPressStartDetails details) => _handleEngage();

  void _handlePanStart(DragStartDetails details) {
    // Under DragStartBehavior.start this position is where the recognizer won
    // the arena — already past touch slop — so baselining here keeps the slop
    // distance out of the emitted value delta.
    _panOrigin = details.globalPosition;
    _handleEngage();
  }

  /// Shared by both engage routes: creates the engine, seeds the rail's first
  /// frame at rest, shows the overlay and fires the engage haptic. Guarded so
  /// double-engagement is impossible regardless of arena behaviour.
  void _handleEngage() {
    if (_engine != null) return;
    widget.onHoldBegin?.call();
    final engine = HoldAdjustEngine(
      config: widget.config,
      startValue: widget.getStartValue(),
    );
    // Seeds the rail's first frame at rest so it isn't blank until the first
    // move event. Each route's origin is set at this same moment, so zero drag
    // means the same thing for both.
    final atRest = engine.onDrag(Offset.zero);
    setState(() {
      _engine = engine;
      _lastEvent = atRest;
    });
    _overlayController.show();
    _fireHaptic(widget.engageHaptic);
  }

  // Toward screen centre is screen-right for a leftEdge button (raw dx is
  // already positive) and screen-left for a rightEdge one, whose dx is negated
  // to match the engine's "positive means toward precision".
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

  /// Shared by both engage routes' move callbacks. [relativeToOrigin] is
  /// already oriented (dy negated, dx side-oriented) by the caller.
  void _applyDrag(Offset relativeToOrigin) {
    final engine = _engine;
    if (engine == null) return;
    final event = engine.onDrag(relativeToOrigin);
    // One event fires at most one haptic, strongest wins.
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

  /// Shared by both engage routes' end/cancel callbacks. Only fires
  /// [HoldAdjustControl.onHoldEnd] when a hold was actually engaged, so a
  /// cancel the arena delivers without a preceding engage can't pair an end
  /// against a begin that never happened.
  void _handleRelease() {
    final wasEngaged = _engine != null;
    _panOrigin = null;
    _overlayController.hide();
    setState(() {
      _engine = null;
      _lastEvent = null;
    });
    if (wasEngaged) widget.onHoldEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final mirrored = widget.side == HoldAdjustSide.leftEdge;
    return CompositedTransformTarget(
      link: _railAnchor,
      child: OverlayPortal(
        controller: _overlayController,
        // Overlay gives a non-positioned entry tight fullscreen constraints.
        // Align must wrap the follower (not the reverse) so it absorbs that
        // tight constraint and loosens it for its child, leaving the follower
        // sized to the rail stack rather than the screen — the size the
        // FollowerLayer's anchor maths runs against.
        overlayChildBuilder: (context) => Align(
          child: CompositedTransformFollower(
            link: _railAnchor,
            showWhenUnlinked: false,
            // The rail opens toward screen centre: right for a leftEdge
            // button, left for a rightEdge one.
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
      // Engaged matches the rail's surface; tinting to primary would hide a
      // primary-coloured glyph.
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

/// The overlay's full assembly: the chevron+ribbon+chevron rail (keyed
/// `hold-adjust-rail`, sized [width] x [length]), plus the readout pill above
/// and zone-label pill below when [showReadout]/[showZoneLabel] opt them in.
///
/// The outer [SizedBox] pins the stack's reported width to [width], and each
/// pill sits in an [OverflowBox] so it can paint wider without feeding that
/// width back into the reported size. Anchoring depends on it:
/// [_HoldAdjustControlState.build]'s `CompositedTransformFollower` computes
/// its anchors from this widget's reported size, so a pill-dependent width
/// would offset the rail differently per control.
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
            // deferToChild sizes this to its finite child rather than the
            // incoming constraints' biggest, which is unbounded in height
            // under the Align/follower chain above and would report an
            // infinite size here, producing a NaN alignment offset.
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
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      event.zone.label,
                      key: const Key('hold-adjust-zone-label'),
                      style: textTheme.labelSmall,
                    ),
                    Text(
                      ' · ${event.pullPx.round()}px',
                      key: const Key('hold-adjust-pull'),
                      style: textTheme.labelSmall,
                    ),
                  ],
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

/// A small stadium-shaped surface for the readout/zone-label text, styled to
/// match the rail.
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

/// Draws the ticks [ribbonLayoutFor] returns, plus a full-rail end-stop line —
/// heavier than a major tick — at each [ClampedRange] bound in view. An
/// [UnboundedRange] draws no end stops.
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
