import 'dart:ui' as ui;

/// The shipped look. Every consumer takes a [MapLayerStyle] defaulting to
/// this, so a test can pin the values its assertion depends on rather than
/// inheriting whatever the design currently is.
const kMapLayerStyle = MapLayerStyle();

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

  /// Ends of the native hull surface's edge/interior ramp (`hulls_binding.dart`):
  /// rim [clusterHullRingOuterColor], depths [clusterHullRingInnerColor].
  final ui.Color clusterHullRingOuterColor;
  final ui.Color clusterHullRingInnerColor;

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
