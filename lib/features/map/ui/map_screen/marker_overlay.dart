/// Frame-cadence marker overlay: paints [MarkerOverlayModel]'s ground dots,
/// connectors and cards at their projected screen position every engine
/// tick, off [MapPatinaState.projections] alone — no provider, no rebuild, no
/// `setState` on this path (`marker_overlay_model.dart` is the
/// content-cadence side).
library;

import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'marker_card.dart';
import 'marker_connector_path.dart';
import 'marker_overlay_model.dart';
import '../map_layer_style.dart';
import '../marker/marker_style.dart';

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

/// [entry]'s seed pair from [projections], or null when it's behind the
/// camera (a NaN pair), not yet covered by [projections], or outside
/// [bounds]. The shared per-entry lookup behind [visibleDotOffsets] and
/// [connectorAnchorsFor]'s dot end, so the two can never disagree on where a
/// seed's dot sits.
Offset? _seedOffset(MarkerEntry entry, Float64List projections, Rect bounds) {
  final lngIdx = entry.seedIdx * 2;
  final latIdx = lngIdx + 1;
  if (latIdx >= projections.length) return null;
  final x = projections[lngIdx];
  final y = projections[latIdx];
  if (x.isNaN || y.isNaN) return null;
  final offset = Offset(x, y);
  return bounds.contains(offset) ? offset : null;
}

/// The on-screen offsets [model]'s dots paint at this frame: [projections]'
/// pair at each entry's [MarkerEntry.seedIdx], skipping a NaN pair (behind
/// camera), a pair [projections] doesn't (yet) cover (a content-cadence
/// entry list racing a frame-cadence buffer mid-resize), and any point
/// outside [canvasSize] padded by [kMarkerDotCullMarginPx]. Shared by
/// [MarkerGroundPainter] and its own tests so the two can never disagree on
/// what "visible" means.
///
/// Independent of [connectorAnchorsFor]: a dot's own visibility never
/// depends on its card's centroid being resolvable, so a marker whose
/// connector is culled (or whose card hasn't landed) still ties down to a
/// dot.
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
    final offset = _seedOffset(entry, projections, bounds);
    if (offset != null) offsets.add(offset);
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

/// This frame's connector anchors for [entry]: the card's bottom-centre --
/// [kMarkerCardFloatPx] above the centroid anchor, exactly where
/// [MarkerFlowDelegate] centres a card's own bottom edge, so the elbow
/// solver ([connectorRouteFor]) routes against the same point the card
/// actually sits on -- and the seed dot at its own projected position.
///
/// Skipped like [cardAnchorOffset]/[visibleDotOffsets]: a NaN pair (behind
/// camera) or an index [projections] doesn't (yet) cover on *either* end
/// drops the whole connector -- a route anchored on only one end reads as a
/// bug, not a partial draw. Visibility differs from a single point's cull,
/// though: the connector survives if *either* end is inside [bounds], since
/// a long elbow can cross the visible canvas while both its own endpoints
/// sit outside it. That is a deliberate simplification, not a true
/// path/rect intersection -- a connector strung between two distant
/// off-screen points can still be wrongly culled -- accepted because
/// [bounds] already carries the generous card margin.
({Offset cardScreen, Offset groundScreen})? connectorAnchorsFor(
  MarkerEntry entry,
  Float64List projections,
  Rect bounds,
) {
  final centroidLngIdx = entry.centroidIdx * 2;
  final centroidLatIdx = centroidLngIdx + 1;
  final seedLngIdx = entry.seedIdx * 2;
  final seedLatIdx = seedLngIdx + 1;
  if (centroidLatIdx >= projections.length ||
      seedLatIdx >= projections.length) {
    return null;
  }
  final centroidX = projections[centroidLngIdx];
  final centroidY = projections[centroidLatIdx];
  final seedX = projections[seedLngIdx];
  final seedY = projections[seedLatIdx];
  if (centroidX.isNaN || centroidY.isNaN || seedX.isNaN || seedY.isNaN) {
    return null;
  }
  final cardScreen = Offset(centroidX, centroidY - kMarkerCardFloatPx);
  final groundScreen = Offset(seedX, seedY);
  if (!bounds.contains(cardScreen) && !bounds.contains(groundScreen)) {
    return null;
  }
  return (cardScreen: cardScreen, groundScreen: groundScreen);
}

/// Paints one connector then one dot per [model] entry at [projections]'
/// current value — the layer beneath the cards, one canvas pass for both.
/// A connector is the elbow [connectorRouteFor] routes between
/// [connectorAnchorsFor]'s two points, drawn as [elbowPathFor]'s stroked
/// outline plus [pointerPathFor]'s filled triangle at the card end.
///
/// A dot's own visibility ([visibleDotOffsets]'s rule) is independent of its
/// connector's (gated on the card-anchor cull margin, and on the solver
/// finding a route at all): a marker whose card hasn't resolved, or whose
/// connector is culled or suppressed, still ties down to a dot.
/// [projections] is this painter's `repaint` listenable — Flutter
/// re-invokes [paint] on every value change without rebuilding the widget
/// that owns this delegate.
class MarkerGroundPainter extends CustomPainter {
  MarkerGroundPainter({required this.model, required this.projections})
    : super(repaint: projections);

  final MarkerOverlayModel model;
  final ValueListenable<Float64List?> projections;

  @override
  void paint(Canvas canvas, Size size) {
    final points = projections.value;
    if (points == null) return;
    final cardBounds = Rect.fromLTWH(
      -kMarkerCardCullMarginPx,
      -kMarkerCardCullMarginPx,
      size.width + 2 * kMarkerCardCullMarginPx,
      size.height + 2 * kMarkerCardCullMarginPx,
    );
    final dotBounds = Rect.fromLTWH(
      -kMarkerDotCullMarginPx,
      -kMarkerDotCullMarginPx,
      size.width + 2 * kMarkerDotCullMarginPx,
      size.height + 2 * kMarkerDotCullMarginPx,
    );
    final elbowPaint = Paint()
      ..color = kMarkerStyle.connectorColor
      ..strokeWidth = kMarkerStyle.connectorStrokeWidthPx
      ..style = PaintingStyle.stroke;
    final pointerPaint = Paint()..color = kMarkerStyle.connectorColor;
    final dotPaint = Paint()..color = kMapLayerStyle.groundDotColor;
    for (final entry in model.entries) {
      final anchors = connectorAnchorsFor(entry, points, cardBounds);
      if (anchors != null) {
        final route = connectorRouteFor(
          entry.form,
          anchors.cardScreen,
          anchors.groundScreen,
        );
        if (route != null) {
          canvas.drawPath(elbowPathFor(route), elbowPaint);
          canvas.drawPath(pointerPathFor(route), pointerPaint);
        }
      }
      final dot = _seedOffset(entry, points, dotBounds);
      if (dot != null) {
        canvas.drawCircle(dot, kMapLayerStyle.groundDotRadiusPx, dotPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant MarkerGroundPainter oldDelegate) =>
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

/// Ground-dot/connector and card layers mounted above `MapPatina`, inside an
/// `IgnorePointer` so taps stay with the map beneath it. Fills whatever
/// space its parent gives it — mount it as a `MapPatina` sibling in the same
/// `Stack` so both share one coordinate space and a dot, line or card lands
/// exactly on its engine-projected pixel. Dots and connectors paint
/// underneath cards, all off the same [projections] tick.
class MarkerOverlay extends StatelessWidget {
  const MarkerOverlay({super.key, required this.model, required this.projections});

  final MarkerOverlayModel model;
  final ValueListenable<Float64List?> projections;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      CustomPaint(
        size: Size.infinite,
        painter: MarkerGroundPainter(model: model, projections: projections),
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
