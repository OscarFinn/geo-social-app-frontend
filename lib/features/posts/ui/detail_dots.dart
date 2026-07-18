import 'package:flutter/material.dart';

/// Siblings above which the whole set no longer fits as literal dots — past
/// this, [DetailDots] shows a scrolling window instead.
const _kWindowThreshold = 7;

/// Number of dots visible at once once [_kWindowThreshold] is exceeded.
const _kWindowSize = 7;

const _kActiveDotSize = 8.0;
const _kNormalDotSize = 6.0;

/// Size a window-edge dot shrinks to when it stands in for siblings the
/// window doesn't have room to show.
const _kShrunkDotSize = 4.0;

const _kDotSpacing = 6.0;

/// The content detent's sibling-position readout (docs/ux-guidelines.md §6):
/// one dot per loaded sibling, the active one emphasized, replacing the
/// literal "x / y" counter. Past [_kWindowThreshold] siblings only a
/// [_kWindowSize] window around the active dot renders — Instagram-style,
/// with the window's own edges shrunk to signal "more, not shown"; a window
/// edge that happens to be the true first or last sibling never shrinks,
/// since there's nothing beyond it to hide. Display-only: paging is a card
/// gesture, not a dot tap.
class DetailDots extends StatelessWidget {
  const DetailDots({
    super.key,
    required this.total,
    required this.activeIndex,
    this.showLoadingDot = false,
  });

  /// Number of siblings loaded so far — not `PostDetailEntry.siblingIds`'s
  /// length, which may still be larger while a page is in flight.
  final int total;

  final int activeIndex;

  /// True when the user has paged to the end of the loaded set but more
  /// siblings are named and still fetching — shows a trailing loading dot
  /// after the last loaded one.
  final bool showLoadingDot;

  @override
  Widget build(BuildContext context) {
    if (total <= 0) return const SizedBox.shrink();

    final int start;
    final int end;
    if (total <= _kWindowThreshold) {
      start = 0;
      end = total - 1;
    } else {
      final half = _kWindowSize ~/ 2;
      final maxStart = total - _kWindowSize;
      start = (activeIndex - half).clamp(0, maxStart);
      end = start + _kWindowSize - 1;
    }

    double sizeFor(int i) {
      if (i == activeIndex) return _kActiveDotSize;
      final atShrunkStart = i == start && start > 0;
      final atShrunkEnd = i == end && end < total - 1;
      return atShrunkStart || atShrunkEnd ? _kShrunkDotSize : _kNormalDotSize;
    }

    return IgnorePointer(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = start; i <= end; i++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: _kDotSpacing / 2),
              child: _Dot(
                key: ValueKey('dot-$i'),
                size: sizeFor(i),
                active: i == activeIndex,
              ),
            ),
          if (showLoadingDot)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: _kDotSpacing / 2),
              child: _LoadingDot(key: Key('dot-loading')),
            ),
        ],
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({super.key, required this.size, required this.active});

  final double size;
  final bool active;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: active ? 1.0 : 0.5),
        ),
      );
}

/// Stands in for a sibling named by `siblingIds` but not loaded yet.
class _LoadingDot extends StatelessWidget {
  const _LoadingDot({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox(
        width: _kActiveDotSize,
        height: _kActiveDotSize,
        child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.white70),
      );
}
