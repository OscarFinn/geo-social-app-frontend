/// The drill list's focal post: the item whose geometry contains a fixed
/// horizontal reading line partway down the list's own viewport, with a
/// nearest-above and first-post fallback when nothing straddles it, and a
/// rest-at-top exception so the list opens on the first post rather than
/// whatever nominally sits under the line before any real scrolling has
/// happened. [PostList] and `PostDetailPanel` both publish here, never
/// mounted together — this file only holds the geometry rule and the
/// published signal.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Where the reading line sits, as a fraction of the list viewport's height
/// measured down from its top edge — the focal-post rule hands focus to
/// whichever item's geometry contains this line.
const kFocalLineFraction = 1 / 3;

/// Scroll-offset tolerance, in pixels, under which the list counts as
/// resting at its top. Within it the first post is focal outright,
/// regardless of the line — a short first card can end above the line at
/// rest, before any real scrolling has happened.
const kFocalRestScrollTolerancePx = 4.0;

/// One list item's vertical position relative to the list's own viewport,
/// measured after layout: [top] is viewport-local (0 = flush with the
/// viewport's top edge, negative = the item extends above it, i.e. has
/// scrolled past). [height] is the item's own on-screen height.
typedef PostItemGeometry = ({String postId, double top, double height});

/// The drill list's focal-post rule: the id of the [items] entry (given in
/// on-screen top-to-bottom order) whose geometry contains the reading line
/// at [lineFraction] of [viewportHeight]. Falls back to the nearest item
/// above the line, then to [items]'s own first entry, when none straddles
/// it. While [scrollOffset]'s magnitude is at or under [restScrollTolerance],
/// the first item wins outright, line ignored. Null only for empty [items].
String? computeFocalPostId({
  required List<PostItemGeometry> items,
  required double viewportHeight,
  required double lineFraction,
  required double scrollOffset,
  required double restScrollTolerance,
}) {
  if (items.isEmpty) return null;
  if (scrollOffset.abs() <= restScrollTolerance) return items.first.postId;

  final line = viewportHeight * lineFraction;

  PostItemGeometry? nearestAbove;
  for (final item in items) {
    if (item.height <= 0) continue;
    if (item.top <= line && line < item.top + item.height) return item.postId;
    if (item.top + item.height <= line) nearestAbove = item;
  }
  return nearestAbove?.postId ?? items.first.postId;
}

/// [current] is the drill list's (or, while topmost, post detail's) focal
/// post id — null before first measurement and once neither is on screen.
/// [requestedStep] is the ∨ stepper's one-shot bid to scroll the list to a
/// given post — [PostList] is the sole consumer, clearing it once handled
/// via [FocalPostNotifier.clearStepRequest], so it's null between bids
/// rather than "the last requested post".
typedef FocalPostState = ({String? current, String? requestedStep});

class FocalPostNotifier extends Notifier<FocalPostState> {
  @override
  FocalPostState build() => (current: null, requestedStep: null);

  /// Sets the focal post id. A no-op when it's already the current value —
  /// [PostList] republishes on every recompute, and only an actual change
  /// should notify listeners (e.g. [PostListItem]'s highlight).
  void publish(String? postId) {
    if (state.current == postId) return;
    state = (current: postId, requestedStep: state.requestedStep);
  }

  /// Records the ∨ stepper's bid to scroll the list to [postId].
  void requestStep(String postId) =>
      state = (current: state.current, requestedStep: postId);

  void clearStepRequest() =>
      state = (current: state.current, requestedStep: null);
}

final focalPostProvider = NotifierProvider<FocalPostNotifier, FocalPostState>(
  FocalPostNotifier.new,
  name: 'focalPost',
);
