import 'package:flutter_riverpod/flutter_riverpod.dart';

enum PanelHeight {
  small(0.25),
  medium(0.45),
  large(0.70);

  const PanelHeight(this.fraction);

  /// Screen-height fraction this height occupies.
  final double fraction;
}

class PanelHeightNotifier extends Notifier<PanelHeight> {
  @override
  PanelHeight build() => PanelHeight.large;

  /// Called when the sheet settles at a snap point. No-op if already there.
  void settle(PanelHeight height) {
    if (state == height) return;
    state = height;
  }
}

final panelHeightProvider =
    NotifierProvider<PanelHeightNotifier, PanelHeight>(
  PanelHeightNotifier.new,
  name: 'panelHeight',
);
