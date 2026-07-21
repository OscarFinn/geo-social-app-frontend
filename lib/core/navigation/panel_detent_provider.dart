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

/// A panel's one-shot bid to move the sheet to a specific detent — e.g. the
/// content-detent action bar's comment count asking for room to read
/// comments. The map host is the sole consumer: it animates the sheet
/// controller to the (policy-clamped) target and calls [clear] once handled,
/// so the state is null between bids rather than "the last requested detent".
class PanelDetentRequestNotifier extends Notifier<PanelDetent?> {
  @override
  PanelDetent? build() => null;

  void request(PanelDetent detent) => state = detent;

  void clear() => state = null;
}

final panelDetentRequestProvider =
    NotifierProvider<PanelDetentRequestNotifier, PanelDetent?>(
      PanelDetentRequestNotifier.new,
      name: 'panelDetentRequest',
    );
