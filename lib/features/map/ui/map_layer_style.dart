import 'dart:ui' as ui;

/// The shipped look. Every consumer takes a [MapLayerStyle] defaulting to
/// this, so a test can pin the values its assertion depends on rather than
/// inheriting whatever the design currently is.
const kMapLayerStyle = MapLayerStyle();

/// Count bands the rim colour list spans before its last entry stands for
/// every deeper one. Tunable.
const int kClusterRimBandCount = 6;

/// Rim stroke width, in screen pixels. Tunable.
const double kClusterRimStrokeWidthPx = 2.0;

/// Ring stroke width, in screen pixels. Tunable.
const double kClusterRingStrokeWidthPx = 1.0;

/// Alpha the rings draw the rim colour at. Tunable.
const double kClusterRingAlpha = 0.25;

/// Alpha the gradient fill starts at, on the rim. Tunable.
const double kClusterFillEdgeAlpha = 0.6;

/// Alpha the gradient fill settles to in the interior. Tunable.
const double kClusterFillInteriorAlpha = 0.1;

/// Fraction of a shape's depth the fill's gradient runs over before the
/// interior colour holds. Tunable.
const double kClusterFillSpan = 0.5;

/// Ghost rim stroke width, in screen pixels. Tunable.
const double kGhostRimStrokeWidthPx = 2.0;

/// Paint for the map's own vector layers: cluster hull colours, the ghost
/// stratum a drill leaves behind, and the ground dot. Marker bitmaps and
/// their connector are `marker_style.dart`'s; the patina's own layers are
/// `patina_layer_style.dart`'s.
///
/// Colours are `ui.Color`. Roles are named separately even where they
/// currently share a value — two roles that happen to be the same shade
/// today must still be retunable apart.
class MapLayerStyle {
  const MapLayerStyle({
    this.clusterHullRingOuterColor = const ui.Color.fromARGB(255, 23, 94, 170),
    this.clusterHullRingInnerColor = const ui.Color.fromARGB(255, 42, 255, 163),
    this.ghostHullOutlineColor = const ui.Color.fromARGB(255, 61, 83, 107),
    this.ghostCircleOpacity = 0.35,
    this.groundDotColor = const ui.Color(0xFFFFFFFF),
    this.groundDotRadiusPx = 8.0,
  });

  // ── Live clusters ──────────────────────────────────────────────────────────

  /// Ends of a cluster shape's edge/interior gradient (`shapes_binding.dart`):
  /// rim [clusterHullRingOuterColor], depths [clusterHullRingInnerColor].
  final ui.Color clusterHullRingOuterColor;
  final ui.Color clusterHullRingInnerColor;

  /// Rim colour per count band, band 1 first — the shade a cluster's outline
  /// and gradient start from, so density reads as colour as well as rings.
  /// Every band is the one rim colour until the list is filled in per band.
  List<ui.Color> get clusterRimColorsByBand =>
      List.filled(kClusterRimBandCount, clusterHullRingOuterColor);

  /// [clusterRimColorsByBand]'s entry for a 1-based [band], the last entry
  /// standing for every band past the list's end.
  ui.Color clusterRimColorForBand(int band) {
    final colors = clusterRimColorsByBand;
    return colors[(band - 1).clamp(0, colors.length - 1)];
  }

  // ── Ghost stratum ──────────────────────────────────────────────────────────

  /// The scoped-out cells a drill leaves visible beneath the live ones.
  final ui.Color ghostHullOutlineColor;

  /// Dim, but not hidden — enough to read as background rather than another
  /// interactive layer.
  final double ghostCircleOpacity;

  // ── Ground tie ─────────────────────────────────────────────────────────────

  /// The dot at a cluster seed's real GPS coordinate, lying on the map plane.
  final ui.Color groundDotColor;
  final double groundDotRadiusPx;
}
