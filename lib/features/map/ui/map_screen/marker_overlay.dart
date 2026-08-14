/// Frame-cadence marker overlay: paints [MarkerOverlayModel]'s ground dots
/// and cards at their projected screen position every engine tick, off
/// [MapPatinaState.projections] alone — no provider, no rebuild, no
/// `setState` on this path (`marker_overlay_model.dart` is the
/// content-cadence side).
library;

import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'marker_card.dart';
import 'marker_overlay_model.dart';
import '../map_layer_style.dart';

/// Screen-space margin outside the canvas a projected dot still counts as
/// visible — generous enough that a dot mid-cross at the viewport edge
/// doesn't pop out one frame early. Tunable.
const double kMarkerDotCullMarginPx = 24.0;

/// Screen-px lift of a card above its centroid anchor.
///
/// Ported from the value the maplibre-era symbol layers applied as their
/// `icon-translate` float. That value carries no per-platform divisor —
/// only the bitmaps' own *composition* scale differs by platform, never a
/// screen-space translate — and this overlay's projections are already
/// uniform logical px on both platforms, so the number crosses unchanged.
/// Device-tuning knob.
const double kMarkerCardFloatPx = 32.0;

/// Screen-space margin outside the canvas a card's centroid anchor still
/// counts as visible. Wider than [kMarkerDotCullMarginPx]: a card spans
/// outward from its anchor in every direction (sideways to centre itself,
/// upward by its own height plus [kMarkerCardFloatPx]), so an anchor just
/// past the dot's margin can still have card pixels on screen. Tunable.
const double kMarkerCardCullMarginPx = 140.0;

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

/// This frame's card anchor for [entry]: [projections]' pair at its
/// [MarkerEntry.centroidIdx], or null when it's behind the camera (a NaN
/// pair), not yet covered by [projections] (a content-cadence entry list
/// racing a frame-cadence buffer mid-resize), or outside [bounds]. Shared by
/// [MarkerFlowDelegate] and its own tests so the two can never disagree on
/// what "visible" means.
Offset? cardAnchorOffset(
  MarkerEntry entry,
  Float64List projections,
  Rect bounds,
) {
  final lngIdx = entry.centroidIdx * 2;
  final latIdx = lngIdx + 1;
  if (latIdx >= projections.length) return null;
  final x = projections[lngIdx];
  final y = projections[latIdx];
  if (x.isNaN || y.isNaN) return null;
  final offset = Offset(x, y);
  return bounds.contains(offset) ? offset : null;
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

/// Positions each [model] entry's card child horizontally centred above its
/// centroid anchor, lifted by [kMarkerCardFloatPx]. Paint order is entry
/// order — depth sorting is a later concern, so an overlap today paints in
/// scene order rather than by screen position.
///
/// [projections] is this delegate's `repaint` listenable: a new engine tick
/// repaints without relaying out or rebuilding the widget that owns it.
/// Layout only needs redoing when [model] itself changes (a fresh
/// content-cadence build), since only then can a child's own natural size
/// have changed.
class MarkerFlowDelegate extends FlowDelegate {
  MarkerFlowDelegate({required this.model, required this.projections})
    : super(repaint: projections);

  final MarkerOverlayModel model;
  final ValueListenable<Float64List?> projections;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      const BoxConstraints();

  @override
  void paintChildren(FlowPaintingContext context) {
    final points = projections.value;
    if (points == null) return;
    final bounds = Rect.fromLTWH(
      -kMarkerCardCullMarginPx,
      -kMarkerCardCullMarginPx,
      context.size.width + 2 * kMarkerCardCullMarginPx,
      context.size.height + 2 * kMarkerCardCullMarginPx,
    );
    for (var i = 0; i < model.entries.length; i++) {
      final anchor = cardAnchorOffset(model.entries[i], points, bounds);
      if (anchor == null) continue;
      final size = context.getChildSize(i);
      if (size == null) continue;
      context.paintChild(
        i,
        transform: Matrix4.translationValues(
          anchor.dx - size.width / 2,
          anchor.dy - size.height - kMarkerCardFloatPx,
          0,
        ),
      );
    }
  }

  @override
  bool shouldRepaint(covariant MarkerFlowDelegate oldDelegate) =>
      oldDelegate.model != model || oldDelegate.projections != projections;

  @override
  bool shouldRelayout(covariant MarkerFlowDelegate oldDelegate) =>
      oldDelegate.model != model;
}

/// Ground-dot and card layers mounted above `MapPatina`, inside an
/// `IgnorePointer` so taps stay with the map beneath it. Fills whatever
/// space its parent gives it — mount it as a `MapPatina` sibling in the same
/// `Stack` so both share one coordinate space and a dot or card lands
/// exactly on its engine-projected pixel. Dots paint underneath cards, both
/// off the same [projections] tick.
class MarkerOverlay extends StatelessWidget {
  const MarkerOverlay({super.key, required this.model, required this.projections});

  final MarkerOverlayModel model;
  final ValueListenable<Float64List?> projections;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      CustomPaint(
        size: Size.infinite,
        painter: MarkerDotPainter(model: model, projections: projections),
      ),
      // .unwrapped: each child is already its own RepaintBoundary below,
      // keyed per marker id so a card's raster survives a reorder in
      // `model.entries` -- the default constructor's automatic (unkeyed)
      // wrapping would defeat that, doubling the boundary and losing the
      // key. No clip: nothing here needs to hard-edge against the layer's
      // own bounds, and clipping would show up as a paint operation on an
      // otherwise empty frame (no projections yet, or every card culled).
      Flow.unwrapped(
        delegate: MarkerFlowDelegate(model: model, projections: projections),
        clipBehavior: Clip.none,
        children: [
          for (final entry in model.entries)
            RepaintBoundary(
              key: ValueKey(entry.id),
              child: MarkerCard(
                form: entry.form,
                previewImages: model.previewImages,
              ),
            ),
        ],
      ),
    ],
  );
}
