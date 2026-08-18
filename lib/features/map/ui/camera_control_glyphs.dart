import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Top of the pitch range the glyph morphs over.
const double kPitchGlyphMaxTiltDegrees = 60.0;

/// Canvas edge for the glyphs built on [cameraGlyphSquare], sized to leave
/// the ghosts' full extent clear of the button's corners. Tunable.
const double kCameraGlyphDefaultSize = 32.0;

/// The square [PitchGlyph] and [ZoomGlyph] are both drawn around: the pitched
/// trapezium's flat end and the zoomed-in square are one shape at one size, so
/// the two controls read as a family.
///
/// [scale] shrinks it about its own centre, which is how [ZoomGlyph] walks the
/// square down to a dot inside its lens.
Rect cameraGlyphSquare(Size size, {double scale = 1.0}) {
  final full = Rect.fromLTRB(
    size.width * 0.18,
    size.height * 0.16,
    size.width * 0.82,
    size.height * 0.84,
  );
  return Rect.fromCenter(
    center: full.center,
    width: full.width * scale,
    height: full.height * scale,
  );
}

/// A classic two-ended compass needle, rotated live by [bearingDegrees] so
/// it keeps pointing at true north; the filled half is north, the outline
/// half south, so orientation reads at a glance.
class CompassGlyph extends StatelessWidget {
  const CompassGlyph({super.key, required this.bearingDegrees, this.size = 20});

  /// The camera bearing — the compass direction screen-up points. The needle
  /// paints its inverse: at bearing 90 (east up) north is screen-left, so the
  /// glyph rotates -90.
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

/// A morphing ground-plane polygon. Two dashed ghost outlines bracket the
/// range — a flat square at tilt 0 and a fully pitched trapezium at
/// [kPitchGlyphMaxTiltDegrees] — while the solid active polygon (gradient
/// fill + stroke + crosshair mesh) lerps between them as [tiltDegrees]
/// changes. The active shape fully squares out at tilt 0: the ghosts carry
/// the trapezium identity, so a top-down camera reads as a plain square.
class PitchGlyph extends StatelessWidget {
  const PitchGlyph({
    super.key,
    required this.tiltDegrees,
    this.size = kCameraGlyphDefaultSize,
    this.activeColor,
  });

  final ValueListenable<double> tiltDegrees;
  final double size;

  /// Overrides the active polygon's colour; defaults to the theme's
  /// [ColorScheme.primary] when null. The pitched-ghost and mesh colours
  /// are derived from this same colour.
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

/// Paints [PitchGlyph]: the two dashed ghosts, the morphing active
/// polygon, and its crosshair mesh. The fractional geometry is hand-tuned
/// — adjust by eye, not by formula.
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

    final flatSquare = cameraGlyphSquare(size);
    _drawDashedPath(canvas, Path()..addRect(flatSquare), ghostFlatPaint);

    final pitchedGhostPath = Path()
      ..moveTo(w * 0.35, h * 0.44)
      ..lineTo(w * 0.65, h * 0.44)
      ..lineTo(w * 0.90, h * 0.84)
      ..lineTo(w * 0.10, h * 0.84)
      ..close();
    _drawDashedPath(canvas, pitchedGhostPath, ghostPitchedPaint);

    final xTopLeft = lerpDouble(flatSquare.left, w * 0.35, t)!;
    final xTopRight = lerpDouble(flatSquare.right, w * 0.65, t)!;
    final xBotRight = lerpDouble(flatSquare.right, w * 0.90, t)!;
    final xBotLeft = lerpDouble(flatSquare.left, w * 0.10, t)!;
    final yTop = lerpDouble(flatSquare.top, h * 0.44, t)!;
    final yBot = flatSquare.bottom;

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

  @override
  bool shouldRepaint(covariant _PitchGroundPlanePainter oldDelegate) =>
      oldDelegate.pitchAngle != pitchAngle ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.flatGhostColor != flatGhostColor;
}

/// How far [ZoomGlyph] shrinks [cameraGlyphSquare] at the wide end of the
/// range — small enough to sit inside the lens with clearance. Tunable.
const double kZoomGlyphMinSquareScale = 0.16;

/// A square growing under a magnifying glass: a speck inside the lens at
/// [minZoom], the full [cameraGlyphSquare] by [maxZoom], with dashed ghosts
/// at both ends of the range as in [PitchGlyph].
///
/// Size lerps linearly in zoom, not in the scale zoom denotes: doubling per
/// level is what the map really does, but it leaves the square visually still
/// across the low end, where most adjustment happens.
class ZoomGlyph extends StatelessWidget {
  const ZoomGlyph({
    super.key,
    required this.zoom,
    required this.minZoom,
    required this.maxZoom,
    this.size = kCameraGlyphDefaultSize,
    this.activeColor,
  });

  final ValueListenable<double> zoom;

  /// The zoom range the square's growth is spread across.
  final double minZoom;
  final double maxZoom;

  final double size;

  /// Overrides the active square's colour; defaults to the theme's
  /// [ColorScheme.primary] when null. The lens and the far ghost derive from
  /// it too.
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final resolvedActiveColor = activeColor ?? scheme.primary;
    final minGhostColor = scheme.onSurface.withValues(alpha: 0.15);
    return ValueListenableBuilder<double>(
      valueListenable: zoom,
      builder: (context, value, _) => CustomPaint(
        size: Size(size, size),
        painter: _ZoomLensPainter(
          zoomFraction: ((value - minZoom) / (maxZoom - minZoom)).clamp(
            0.0,
            1.0,
          ),
          activeColor: resolvedActiveColor,
          minGhostColor: minGhostColor,
        ),
      ),
    );
  }
}

/// Paints [ZoomGlyph]. The fractional geometry is hand-tuned — adjust by eye,
/// not by formula.
class _ZoomLensPainter extends CustomPainter {
  const _ZoomLensPainter({
    required this.zoomFraction,
    required this.activeColor,
    required this.minGhostColor,
  });

  /// Where the camera sits in its zoom range, widest to tightest. Clamped by
  /// the widget.
  final double zoomFraction;

  final Color activeColor;
  final Color minGhostColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // On the square's centre, not the classic off-centre magnifier position,
    // so both glyphs' squares land in the same place in their buttons.
    final centre = cameraGlyphSquare(size).center;
    final lensRadius = w * 0.17;

    final activeRect = cameraGlyphSquare(
      size,
      scale: lerpDouble(kZoomGlyphMinSquareScale, 1.0, zoomFraction)!,
    );

    Paint ghostStroke(Color color) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    _drawDashedPath(
      canvas,
      Path()..addRect(cameraGlyphSquare(size, scale: kZoomGlyphMinSquareScale)),
      ghostStroke(minGhostColor),
    );
    _drawDashedPath(
      canvas,
      Path()..addRect(cameraGlyphSquare(size)),
      ghostStroke(activeColor.withValues(alpha: 0.18)),
    );

    final activeSquare = Path()..addRect(activeRect);
    canvas.drawPath(
      activeSquare,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            activeColor.withValues(alpha: 0.25),
            activeColor.withValues(alpha: 0.06),
          ],
        ).createShader(Rect.fromLTWH(0, 0, w, h))
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      activeSquare,
      Paint()
        ..color = activeColor.withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeJoin = StrokeJoin.round,
    );

    final meshPaint = Paint()
      ..color = activeColor.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawLine(
      Offset(activeRect.center.dx, activeRect.top),
      Offset(activeRect.center.dx, activeRect.bottom),
      meshPaint,
    );
    canvas.drawLine(
      Offset(activeRect.left, activeRect.center.dy),
      Offset(activeRect.right, activeRect.center.dy),
      meshPaint,
    );

    // Last, so the glass sits over what it magnified.
    canvas.drawCircle(
      centre,
      lensRadius,
      Paint()..color = activeColor.withValues(alpha: 0.06),
    );
    canvas.drawCircle(
      centre,
      lensRadius,
      Paint()
        ..color = activeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
    final handleStart = centre + Offset(lensRadius, lensRadius) * math.sqrt1_2;
    canvas.drawLine(
      handleStart,
      Offset(w * 0.94, h * 0.94),
      Paint()
        ..color = activeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _ZoomLensPainter oldDelegate) =>
      oldDelegate.zoomFraction != zoomFraction ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.minGhostColor != minGhostColor;
}
