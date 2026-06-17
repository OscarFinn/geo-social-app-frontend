import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

class ZoomBinNotifier extends Notifier<int> {
  @override
  int build() => zoomBin(kInitialZoom);

  void update(int newBin) {
    if (newBin != state) state = newBin;
  }
}

final zoomBinProvider =
    NotifierProvider<ZoomBinNotifier, int>(ZoomBinNotifier.new,
        name: 'zoomBin');
