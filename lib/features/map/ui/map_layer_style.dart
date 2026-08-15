import 'dart:ui' as ui;

import 'package:geo_social/core/engines/map_render/hull_rings.dart';

/// The shipped look. Every consumer takes a [MapLayerStyle] defaulting to
/// this, so a test can pin the values its assertion depends on rather than
/// inheriting whatever the design currently is.
const kMapLayerStyle = MapLayerStyle();

/// Paint for the map's own vector layers — cluster hulls and circles, the
/// ghost stratum a drill leaves behind, the ground dot, and pin placement.
/// Marker bitmaps and their connector are `marker_style.dart`'s;
/// the patina's own layers are `patina_layer_style.dart`'s.
///
/// Colours are `ui.Color` and reach a layer property through
/// `markerColorHex`. Roles are named separately even where they currently
/// share a value — two roles that happen to be the same shade today must
/// still be retunable apart.
class MapLayerStyle {
  const MapLayerStyle({
    this.clusterDefaultColor = const ui.Color.fromARGB(255, 22, 131, 116),
    this.clusterInListColor = const ui.Color(0xFF666666),
    this.clusterPrimaryColor = const ui.Color(0xFFE05C5C),
    this.clusterHullFillColor = const ui.Color.fromARGB(255, 8, 58, 104),
    this.clusterHullFillOpacity = 0.25,
    this.clusterHullOutlineWidthPx = 3.0,
    this.clusterHullOutlineOpacity = 0.4,
    this.clusterHullRingStepFraction = kDefaultHullRingStepFraction,
    this.clusterHullRingWidthPx = 3.0,
    this.clusterHullRingOpacity = 0.15,
    this.clusterHullRingMaxBlurPx = 3.0,
    this.clusterHullRingOuterColor = const ui.Color.fromARGB(255, 90, 58, 217),
    this.clusterHullRingInnerColor = const ui.Color.fromARGB(255, 139, 226, 57),
    this.clusterHullRingSpanBands = kDefaultHullRingSpanBands,
    this.clusterHullRingCircleBands = 3,
    this.clusterLabelColor = const ui.Color(0xFFFFFFFF),
    this.clusterLabelSizePx = 12.0,
    this.ghostHullFillColor = const ui.Color(0xFF111111),
    this.ghostHullFillOpacity = 0.10,
    this.ghostHullOutlineColor = const ui.Color(0xFF666666),
    this.ghostHullOutlineWidthPx = 2.0,
    this.ghostCircleColor = const ui.Color(0xFF111111),
    this.ghostCircleOpacity = 0.35,
    this.groundDotColor = const ui.Color(0xFFFFFFFF),
    this.groundDotRadiusPx = 8.0,
    this.pinColor = const ui.Color(0xFFE05C5C),
    this.pinDotRadiusPx = 8.0,
    this.pinRadiusColor = const ui.Color(0xFF4A90E2),
    this.pinRadiusFillOpacity = 0.15,
    this.pinRadiusStrokeWidthPx = 1.5,
    this.pinRadiusStrokeOpacity = 0.6,
  });

  // ── Live clusters ──────────────────────────────────────────────────────────

  // patina-migration: the maplibre `hl` highlight ramp these three fed
  // (default/in-list/primary) has no consumer left — cluster paint moved to
  // the engine's native hull surface (hulls_binding.dart), which carries no
  // per-cluster highlight state yet. Kept for whichever revival needs a
  // highlight look again.
  final ui.Color clusterDefaultColor;
  final ui.Color clusterInListColor;
  final ui.Color clusterPrimaryColor;

  /// The hull's translucent body. Also the hulled cell's tap target, so it
  /// stays a real layer however faint it is drawn.
  final ui.Color clusterHullFillColor;
  final double clusterHullFillOpacity;
  final double clusterHullOutlineWidthPx;
  final double clusterHullOutlineOpacity;

  /// Concentric rings growing inward from the hull edge, one per power of ten
  /// members (see `hull_rings.dart`). [clusterHullRingStepFraction] is how
  /// much of the cell one whole step consumes, so the rings are proportional
  /// and a small cell can't be inset past its own width.
  final double clusterHullRingStepFraction;
  final double clusterHullRingWidthPx;
  final double clusterHullRingOpacity;

  /// Blur at the innermost band, ramped from crisp at the outermost. Applies
  /// to hull rings and circle rings alike.
  final double clusterHullRingMaxBlurPx;

  /// Ends of the ring colour ramp, walked in OKLCH so the arc holds its
  /// chroma instead of passing through grey.
  ///
  /// The innermost ring of any cell is [clusterHullRingInnerColor], and each
  /// ring outward steps toward [clusterHullRingOuterColor] — so a cell with
  /// one band is entirely the inner colour and a deep one reaches the outer
  /// colour at its edge. Hue then reads as count on its own, before the rings
  /// are counted.
  final ui.Color clusterHullRingOuterColor;
  final ui.Color clusterHullRingInnerColor;

  /// Bands the ramp spans before it saturates. At 4, a cell's outline reaches
  /// [clusterHullRingOuterColor] once it holds four bands; deeper cells clamp
  /// there rather than running past the colour you chose.
  final int clusterHullRingSpanBands;

  /// Bands the hull-less circles draw. Not a design value — a circle layer
  /// holds one radius, so each band is a declared layer, where the hulls'
  /// bands are unbounded geometry.
  final int clusterHullRingCircleBands;

  /// Count and post-type labels riding on the cluster centroid.
  final ui.Color clusterLabelColor;
  final double clusterLabelSizePx;

  // ── Ghost stratum ──────────────────────────────────────────────────────────

  /// The scoped-out cells a drill leaves visible beneath the live ones.
  /// Carries no `hl`, so it has one flat colour per shape rather than a ramp.
  final ui.Color ghostHullFillColor;
  final double ghostHullFillOpacity;
  final ui.Color ghostHullOutlineColor;
  final double ghostHullOutlineWidthPx;
  final ui.Color ghostCircleColor;

  /// Dim, but not hidden — enough to read as background rather than another
  /// interactive layer.
  final double ghostCircleOpacity;

  // ── Ground tie ─────────────────────────────────────────────────────────────

  /// The dot at a cluster seed's real GPS coordinate, lying on the map plane.
  final ui.Color groundDotColor;
  final double groundDotRadiusPx;

  // ── Pin placement ──────────────────────────────────────────────────────────

  /// The dropped pin. Shares a value with [clusterPrimaryColor] today and
  /// nothing else — the two are unrelated and retune apart.
  final ui.Color pinColor;
  final double pinDotRadiusPx;

  /// The reach ring around a pin being placed: one colour, drawn as both a
  /// wash and a stroke at different opacities.
  final ui.Color pinRadiusColor;
  final double pinRadiusFillOpacity;
  final double pinRadiusStrokeWidthPx;
  final double pinRadiusStrokeOpacity;
}
