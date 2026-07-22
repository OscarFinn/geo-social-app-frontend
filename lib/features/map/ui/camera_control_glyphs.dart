import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

// ── Presentation tunables ───────────────────────────────────────────────
// Not doing UI polish right now — these exist so the shape can be retuned
// without touching the painters.

/// Top of the pitch range this glyph morphs over — our range (0-60°), not
/// the reference design's 0-70°.
const double kPitchGlyphMaxTiltDegrees = 60.0;

/// A classic two-ended compass needle, rotated live by [bearingDegrees] so
/// it keeps pointing at true north. The north half is filled solid in a
/// strong colour and the south half is outline-only — `Icons.explore`'s
/// symmetric glyph gives no orientation cue at a glance, which this fixes.
class CompassGlyph extends StatelessWidget {
  const CompassGlyph({super.key, required this.bearingDegrees, this.size = 20});

  final ValueListenable<double> bearingDegrees;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<double>(
      valueListenable: bearingDegrees,
      builder: (context, bearing, child) =>
          Transform.rotate(angle: -bearing * math.pi / 180, child: child),
      child: CustomPaint(
        size: Size(size, size),
        painter: _CompassNeedlePainter(
          northColor: scheme.error,
          southColor: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _CompassNeedlePainter extends CustomPainter {
  const _CompassNeedlePainter({
    required this.northColor,
    required this.southColor,
  });

  final Color northColor;
  final Color southColor;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height / 2);
    final halfWidth = size.width * 0.2;

    final north = Path()
      ..moveTo(centre.dx, 0)
      ..lineTo(centre.dx - halfWidth, centre.dy)
      ..lineTo(centre.dx + halfWidth, centre.dy)
      ..close();
    canvas.drawPath(north, Paint()..color = northColor);

    final south = Path()
      ..moveTo(centre.dx, size.height)
      ..lineTo(centre.dx - halfWidth, centre.dy)
      ..lineTo(centre.dx + halfWidth, centre.dy)
      ..close();
    canvas.drawPath(
      south,
      Paint()
        ..color = southColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant _CompassNeedlePainter oldDelegate) =>
      oldDelegate.northColor != northColor ||
      oldDelegate.southColor != southColor;
}

/// A morphing ground-plane polygon — ported from the owner's reference
/// design (ratified look and geometry, kept verbatim below). Two dashed
/// ghost outlines bracket the range: a flat square at tilt 0 and a fully
/// pitched trapezium at [kPitchGlyphMaxTiltDegrees]; the solid active
/// polygon (gradient fill + stroke, plus an internal crosshair mesh
/// tracking the morph) lerps between them as [tiltDegrees] changes. Unlike
/// the flat trapezium glyph this replaces, the active shape is allowed to
/// fully square out at tilt 0 — the ghosts alone carry the trapezium
/// identity now, so a top-down camera reads as a plain square, matching
/// what a top-down ground plane actually looks like.
class PitchGlyph extends StatelessWidget {
  const PitchGlyph({
    super.key,
    required this.tiltDegrees,
    this.size = 20,
    this.activeColor,
  });

  final ValueListenable<double> tiltDegrees;
  final double size;

  /// Overrides the active polygon's colour; defaults to the theme's
  /// [ColorScheme.primary] when null. The pitched-ghost and mesh colours
  /// are derived from this same colour (see [_PitchGroundPlanePainter]),
  /// matching the reference design's colour relationships.
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final resolvedActiveColor = activeColor ?? scheme.primary;
    final flatGhostColor = scheme.onSurface.withValues(alpha: 0.15);
    return ValueListenableBuilder<double>(
      valueListenable: tiltDegrees,
      builder: (context, tilt, _) => CustomPaint(
        size: Size(size, size),
        painter: _PitchGroundPlanePainter(
          pitchAngle: tilt.clamp(0.0, kPitchGlyphMaxTiltDegrees),
          activeColor: resolvedActiveColor,
          flatGhostColor: flatGhostColor,
        ),
      ),
    );
  }
}

/// Ported from the owner's reference `_MapPitchIconPainter`, with `t`
/// derived over [kPitchGlyphMaxTiltDegrees] (60°) rather than the
/// reference's 70°, and the flat ghost's colour coming from the theme
/// ([PitchGlyph.flatGhostColor], `onSurface` at low opacity) instead of a
/// hardcoded white — everything else, including the hand-tuned fractional
/// geometry and the dashed-path helper, is kept as-is.
class _PitchGroundPlanePainter extends CustomPainter {
  const _PitchGroundPlanePainter({
    required this.pitchAngle,
    required this.activeColor,
    required this.flatGhostColor,
  });

  final double pitchAngle;
  final Color activeColor;
  final Color flatGhostColor;

  @override
  void paint(Canvas canvas, Size size) {
    final t = (pitchAngle / kPitchGlyphMaxTiltDegrees).clamp(0.0, 1.0);
    final w = size.width;
    final h = size.height;

    final ghostFlatPaint = Paint()
      ..color = flatGhostColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    final ghostPitchedPaint = Paint()
      ..color = activeColor.withValues(alpha: 0.18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    final activeStrokePaint = Paint()
      ..color = activeColor.withValues(alpha: 0.9)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final activeFillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          activeColor.withValues(alpha: 0.25),
          activeColor.withValues(alpha: 0.06),
        ],
      ).createShader(Rect.fromLTWH(0, 0, w, h))
      ..style = PaintingStyle.fill;
    final meshPaint = Paint()
      ..color = activeColor.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    final flatGhostPath = Path()
      ..addRect(Rect.fromLTRB(w * 0.18, h * 0.16, w * 0.82, h * 0.84));
    _drawDashedPath(canvas, flatGhostPath, ghostFlatPaint);

    final pitchedGhostPath = Path()
      ..moveTo(w * 0.35, h * 0.44)
      ..lineTo(w * 0.65, h * 0.44)
      ..lineTo(w * 0.90, h * 0.84)
      ..lineTo(w * 0.10, h * 0.84)
      ..close();
    _drawDashedPath(canvas, pitchedGhostPath, ghostPitchedPaint);

    final xTopLeft = lerpDouble(w * 0.18, w * 0.35, t)!;
    final xTopRight = lerpDouble(w * 0.82, w * 0.65, t)!;
    final xBotRight = lerpDouble(w * 0.82, w * 0.90, t)!;
    final xBotLeft = lerpDouble(w * 0.18, w * 0.10, t)!;
    final yTop = lerpDouble(h * 0.16, h * 0.44, t)!;
    final yBot = h * 0.84; // Fixed through the morph, as the reference does.

    final activePath = Path()
      ..moveTo(xTopLeft, yTop)
      ..lineTo(xTopRight, yTop)
      ..lineTo(xBotRight, yBot)
      ..lineTo(xBotLeft, yBot)
      ..close();
    canvas.drawPath(activePath, activeFillPaint);
    canvas.drawPath(activePath, activeStrokePaint);

    canvas.drawLine(Offset(w * 0.5, yTop), Offset(w * 0.5, yBot), meshPaint);
    final midY = lerpDouble(yTop, yBot, 0.5)!;
    final midLeftX = lerpDouble(xTopLeft, xBotLeft, 0.5)!;
    final midRightX = lerpDouble(xTopRight, xBotRight, 0.5)!;
    canvas.drawLine(Offset(midLeftX, midY), Offset(midRightX, midY), meshPaint);
  }

  void _drawDashedPath(Canvas canvas, Path path, Paint paint) {
    const dashWidth = 3.0;
    const dashSpace = 3.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = (distance + dashWidth).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance += dashWidth + dashSpace;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PitchGroundPlanePainter oldDelegate) =>
      oldDelegate.pitchAngle != pitchAngle ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.flatGhostColor != flatGhostColor;
}
