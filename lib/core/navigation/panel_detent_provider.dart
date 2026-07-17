import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_ux_policy.dart';

/// The last detent the sheet settled at — the remembered height honoured on
/// the next open (clamped to each entry's supported set by the policy).
class PanelDetentNotifier extends Notifier<PanelDetent> {
  @override
  PanelDetent build() => PanelDetent.large;

  /// Called when the sheet settles at a snap point. No-op if already there.
  void settle(PanelDetent detent) {
    if (state == detent) return;
    state = detent;
  }
}

final panelDetentProvider = NotifierProvider<PanelDetentNotifier, PanelDetent>(
  PanelDetentNotifier.new,
  name: 'panelDetent',
);
