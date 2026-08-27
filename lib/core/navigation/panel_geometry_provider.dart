import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_ux_policy.dart';

/// Where the panel sheet last came to rest, and whether the map's framing
/// against it still holds. The sheet host is the sole writer; the map screen
/// listens and applies the engine insets and the camera reframe.
///
/// Deliberately a statement of what the sheet did, not an instruction: the
/// listener decides what a stale framing is worth reframing to.
class PanelGeometry {
  const PanelGeometry({
    required this.fraction,
    required this.detent,
    required this.framingStale,
  });

  /// The sheet's settled height, as a fraction of the screen.
  final double fraction;

  /// The detent [fraction] belongs to.
  final PanelDetent detent;

  /// Whether the map's framing against this geometry is out of date — the
  /// sheet landed on a detent it was not resting at, a programmatic move
  /// (re)placed an entry at its detent, or the point the map frames on has
  /// moved. False for a drag that snapped back onto the detent the sheet
  /// already rested at: its pixel height still moves the insets, but the
  /// framing those insets were solved for is unchanged.
  final bool framingStale;
}

/// Publishes one [PanelGeometry] per sheet event.
///
/// [updateShouldNotify] is unconditional: two settles onto the same fraction
/// and detent are two separate events, and both have to reach the camera
/// side. Listen to this provider; watching it rebuilds on every settle.
class PanelGeometryNotifier extends Notifier<PanelGeometry?> {
  @override
  PanelGeometry? build() => null;

  @override
  bool updateShouldNotify(PanelGeometry? previous, PanelGeometry? next) => true;

  /// The sheet settled at [fraction], the height [detent] means for the
  /// entry on top.
  void settled({
    required double fraction,
    required PanelDetent detent,
    required bool framingStale,
  }) {
    state = PanelGeometry(
      fraction: fraction,
      detent: detent,
      framingStale: framingStale,
    );
  }

  /// The panel stack emptied — there is no sheet to take geometry from, and
  /// the map holds whatever insets a screen with no panel on it takes.
  void emptied() => state = null;
}

final panelGeometryProvider =
    NotifierProvider<PanelGeometryNotifier, PanelGeometry?>(
      PanelGeometryNotifier.new,
      name: 'panelGeometry',
    );
