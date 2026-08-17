/// The drill list's focal post: the topmost currently-unoccluded item, kept
/// stable until enough of it scrolls under the viewport's top edge to hand
/// off to the next one. [PostList] is the sole writer (see its scroll/build
/// wiring); this file only holds the geometry rule and the published signal.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Hidden-from-the-top fraction at which a list item stops being focal and
/// hands off to the next one — a first guess pending on-device feel.
const kFocalOcclusionFraction = 0.05;

/// One list item's vertical position relative to the list's own viewport,
/// measured after layout: [top] is viewport-local (0 = flush with the
/// viewport's top edge, negative = the item extends above it, i.e. has
/// scrolled past). [height] is the item's own on-screen height.
typedef PostItemGeometry = ({String postId, double top, double height});

/// The id of the topmost item in [items] (given in on-screen top-to-bottom
/// order) whose fraction hidden above the viewport's top edge is still under
/// [occlusionThreshold] — the drill list's focal-post rule. An item wholly at
/// or below the top edge (`top >= 0`) is never hidden by this measure; one
/// entirely above it is fully hidden. Returns null when [items] is empty or
/// every item is occluded past the threshold.
String? computeFocalPostId({
  required List<PostItemGeometry> items,
  required double occlusionThreshold,
}) {
  for (final item in items) {
    if (item.height <= 0) continue;
    final hiddenTop = item.top < 0 ? -item.top : 0.0;
    final hiddenFraction = (hiddenTop / item.height).clamp(0.0, 1.0);
    if (hiddenFraction < occlusionThreshold) return item.postId;
  }
  return null;
}

/// Holds the drill list's focal post id — null whenever no drill list is on
/// screen (before first measurement, and whenever [PostList] unmounts,
/// including the drill closing).
class FocalPostNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Sets the focal post id. A no-op when it's already the current value —
  /// [PostList] republishes on every recompute, and only an actual change
  /// should notify listeners (e.g. [PostListItem]'s highlight).
  void publish(String? postId) {
    if (state == postId) return;
    state = postId;
  }
}

final focalPostProvider = NotifierProvider<FocalPostNotifier, String?>(
  FocalPostNotifier.new,
  name: 'focalPost',
);

/// The ∨ stepper's one-shot bid to scroll the drill list to a given post —
/// [PostList] is the sole consumer, clearing the request once handled, so
/// the state is null between bids rather than "the last requested post" (see
/// [PanelDetentRequestNotifier] for the same shape).
class PostStepRequestNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void request(String postId) => state = postId;

  void clear() => state = null;
}

final postStepRequestProvider = NotifierProvider<PostStepRequestNotifier, String?>(
  PostStepRequestNotifier.new,
  name: 'postStepRequest',
);
