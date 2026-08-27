import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Runs [write] at the end of a frame rather than in the caller's own stack,
/// for an engine write a Riverpod listener reaches from inside the refresh
/// pass that notified it. Nothing that pass has already rebuilt may be
/// dirtied again before it ends, and the live engine's pose answer to a
/// write can re-enter before the pass does end — whose handlers write
/// providers. (Measured: `setCamera` never answers within the call itself;
/// the re-entry path is elsewhere, `setInsets` untested.) So the write
/// leaves the pass first.
///
/// Deliberately unconditional, unlike a plain "am I mid-build" guard: the
/// refresh pass runs from a zero-duration timer as often as from a widget
/// build, and in the timer case the scheduler phase reads `idle` while the
/// pass is very much open. `postFrameCallbacks` is the one phase that is
/// never inside a pass, so a write already there goes out directly instead of
/// waiting a whole further frame.
///
/// [alive] is re-checked at run time, so an owner disposed between the call
/// and the frame end never gets the write. Landing at the end of the *next*
/// frame needs that frame to happen at all, hence
/// [SchedulerBinding.ensureVisualUpdate].
void writeOutsideRefreshPass(
  VoidCallback write, {
  required bool Function() alive,
}) {
  if (SchedulerBinding.instance.schedulerPhase ==
      SchedulerPhase.postFrameCallbacks) {
    write();
    return;
  }
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (alive()) write();
  });
  SchedulerBinding.instance.ensureVisualUpdate();
}
