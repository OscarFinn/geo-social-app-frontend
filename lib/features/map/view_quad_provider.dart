import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';

/// The last camera settle's four screen-corner/ground pairs, written from
/// `_onCameraIdle` where they are already captured for the patina pipeline.
/// Null until the first settle.
///
/// Holds the pairs rather than the finished quad because the screen half is
/// what a `GroundToScreen` fit needs, and marker work beyond the on/off
/// screen split — screen-space separation of far-field candidates — is a fit,
/// not a containment test. Readers wanting the ground shape build it with
/// [quadFromCornerPairs].
class ViewQuadNotifier extends Notifier<List<CornerPair>?> {
  @override
  List<CornerPair>? build() => null;

  void update(List<CornerPair> pairs) {
    state = pairs;
  }
}

final viewQuadProvider = NotifierProvider<ViewQuadNotifier, List<CornerPair>?>(
  ViewQuadNotifier.new,
  name: 'viewQuad',
);
