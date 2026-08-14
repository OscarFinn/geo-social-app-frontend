/// Frame-cadence marker overlay: paints [MarkerOverlayModel]'s ground dots at
/// their projected screen position every engine tick, off [MapPatinaState
/// .projections] alone — no provider, no rebuild, no `setState` on this path
/// (`marker_overlay_model.dart` is the content-cadence side).
library;

import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'marker_overlay_model.dart';
import '../map_layer_style.dart';

/// Screen-space margin outside the canvas a projected dot still counts as
/// visible — generous enough that a dot mid-cross at the viewport edge
/// doesn't pop out one frame early. Tunable.
const double kMarkerDotCullMarginPx = 24.0;

/// The on-screen offsets [model]'s dots paint at this frame: [projections]'
/// pair at each entry's [MarkerEntry.seedIdx], skipping a NaN pair (behind
/// camera), a pair [projections] doesn't (yet) cover (a content-cadence
/// entry list racing a frame-cadence buffer mid-resize), and any point
/// outside [canvasSize] padded by [kMarkerDotCullMarginPx]. Shared by
/// [MarkerDotPainter] and its own tests so the two can never disagree on
/// what "visible" means.
List<Offset> visibleDotOffsets(
  MarkerOverlayModel model,
  Float64List projections,
  Size canvasSize,
) {
  final bounds = Rect.fromLTWH(
    -kMarkerDotCullMarginPx,
    -kMarkerDotCullMarginPx,
    canvasSize.width + 2 * kMarkerDotCullMarginPx,
    canvasSize.height + 2 * kMarkerDotCullMarginPx,
  );
  final offsets = <Offset>[];
  for (final entry in model.entries) {
    final lngIdx = entry.seedIdx * 2;
    final latIdx = lngIdx + 1;
    if (latIdx >= projections.length) continue;
    final x = projections[lngIdx];
    final y = projections[latIdx];
    if (x.isNaN || y.isNaN) continue;
    final offset = Offset(x, y);
    if (bounds.contains(offset)) offsets.add(offset);
  }
  return offsets;
}

/// Paints one dot per [model] entry at [projections]' current value, in
/// [kMapLayerStyle]'s ground-dot colour/radius — a fixed screen-px size,
/// deliberately unlike the map-plane-scaled dot layer it replaces.
/// [projections] is this painter's `repaint` listenable — Flutter re-invokes
/// [paint] on every value change without rebuilding the widget that owns
/// this delegate.
class MarkerDotPainter extends CustomPainter {
  MarkerDotPainter({required this.model, required this.projections})
    : super(repaint: projections);

  final MarkerOverlayModel model;
  final ValueListenable<Float64List?> projections;

  @override
  void paint(Canvas canvas, Size size) {
    final points = projections.value;
    if (points == null) return;
    final paint = Paint()..color = kMapLayerStyle.groundDotColor;
    for (final offset in visibleDotOffsets(model, points, size)) {
      canvas.drawCircle(offset, kMapLayerStyle.groundDotRadiusPx, paint);
    }
  }

  @override
  bool shouldRepaint(covariant MarkerDotPainter oldDelegate) =>
      oldDelegate.model != model || oldDelegate.projections != projections;
}

/// Ground-dot layer mounted above `MapPatina`, inside an `IgnorePointer` so
/// taps stay with the map beneath it. Fills whatever space its parent gives
/// it — mount it as a `MapPatina` sibling in the same `Stack` so both share
/// one coordinate space and a dot lands exactly on its engine-projected
/// pixel.
class MarkerOverlay extends StatelessWidget {
  const MarkerOverlay({super.key, required this.model, required this.projections});

  final MarkerOverlayModel model;
  final ValueListenable<Float64List?> projections;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.infinite,
    painter: MarkerDotPainter(model: model, projections: projections),
  );
}
