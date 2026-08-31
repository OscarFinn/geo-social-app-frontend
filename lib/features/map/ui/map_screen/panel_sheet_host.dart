/// The map screen's panel sheet: the draggable sheet itself, the detent
/// fractions every mover agrees on, the settle-detection loop, and the
/// registry that mounts each feature's own screen inside it.
///
/// The camera is not touched from here. Every settle is published to
/// [panelGeometryProvider]; the map screen listens and applies the engine
/// insets and any reframe that follows.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_geometry_provider.dart';
import 'package:geo_social/core/navigation/panel_region.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import '../../../auth/ui/guest_gate.dart';
import '../../../posts/create_post_provider.dart';
import '../../../posts/paged_posts_provider.dart';
import '../../../posts/post_detail_mode_provider.dart';
import '../../../posts/ui/post_card.dart';
import '../../../posts/ui/post_detail_panel.dart';
import '../../../profile/ui/drafts_screen.dart';
import '../../../profile/ui/edit_profile_screen.dart';
import '../../../profile/ui/recently_deleted_screen.dart';
import '../../../social/ui/friends_screen.dart';
import '../../../social/ui/user_profile_screen.dart';
import '../../../social/ui/user_search_screen.dart';
import '../../map_director_provider.dart';
import '../../map_focus_provider.dart';
import '../cluster_panel.dart';
import './compose_panel.dart';
import './pin_placement_surface.dart';

/// The map screen's handle onto the sheet: the two moves that are driven
/// from outside the host. A no-op until the host mounts and binds itself.
class PanelSheetController {
  _PanelSheetHostState? _host;

  /// A bare-map tap under the yielding law: steps the sheet down to the
  /// policy's landing detent and hands the map back.
  Future<void> mapTapYield() =>
      _host?.mapTapYield() ?? Future<void>.value(null);

  /// `MapScreenTestHooks.settleToMedium`'s implementation.
  Future<void> settleTopToMedium() =>
      _host?.settleTopToMedium() ?? Future<void>.value(null);
}

/// Hosts the panel sheet for whatever entry is on top of
/// [panelStackProvider], and stays mounted with an empty stack — the
/// push/pop choreography and the detent-request bid both have to be live
/// before there is a sheet to move.
class PanelSheetHost extends ConsumerStatefulWidget {
  const PanelSheetHost({
    super.key,
    required this.controller,
    required this.placement,
  });

  final PanelSheetController controller;

  /// The compose surface a `CreatePostEntry` mounts the form of, and whose
  /// dismissal a collapse below the smallest detent triggers.
  final PinPlacementController placement;

  @override
  ConsumerState<PanelSheetHost> createState() => _PanelSheetHostState();
}

class _PanelSheetHostState extends ConsumerState<PanelSheetHost> {
  final _sheetController = DraggableScrollableController();

  final _subscriptions = <ProviderSubscription<Object?>>[];

  @override
  void initState() {
    super.initState();
    widget.controller._host = this;
    _sheetController.addListener(_onSheetSizeChanged);
    _registerListeners();
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    if (identical(widget.controller._host, this)) {
      widget.controller._host = null;
    }
    _sheetController.dispose();
    super.dispose();
  }

  /// Defers [write] to end-of-frame unless the scheduler is already idle. The
  /// sheet controller notifies during layout whenever a panel push/pop/replace
  /// gives the sheet a new initial size, and provider writes are illegal
  /// mid-build.
  void _writeOutsideBuild(VoidCallback write) {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      write();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) write();
    });
  }

  void _onSheetSizeChanged() {
    if (!_sheetController.isAttached) return;
    final size = _sheetController.size;
    const epsilon = 0.003;

    if (size < epsilon) {
      // Dismissing an edit-draft ends the surface outright — it has no
      // placement to return to, and a bare collapse would leave
      // composeProvider active with no panel, which the director reads
      // as a placement return against anchors that were never set.
      final stack = ref.read(panelStackProvider);
      final top = stack.isEmpty ? null : stack.last;
      if (top case CreatePostEntry(:final draft) when draft != null) {
        _writeOutsideBuild(widget.placement.cancelCreate);
      } else {
        _writeOutsideBuild(
          () => ref.read(panelStackProvider.notifier).collapse(),
        );
      }
      return;
    }

    final stack = ref.read(panelStackProvider);
    if (stack.isEmpty) return;
    for (final d in stack.last.supportedDetents) {
      final fraction = _fractionFor(d, stack.last);
      if ((size - fraction).abs() < epsilon) {
        // A detent change re-centres and refits the zoom for the new band, as
        // if the entry had opened at this detent. Settling back onto the
        // current detent leaves the framing alone, so a jiggle never animates
        // the camera — only the insets follow the sheet's pixel height.
        final detentChanged = ref.read(panelDetentProvider) != d;
        _writeOutsideBuild(() {
          ref.read(panelDetentProvider.notifier).settle(d);
          _publishGeometry(d, fraction, framingStale: detentChanged);
        });
        break;
      }
    }
  }

  void _publishGeometry(
    PanelDetent detent,
    double fraction, {
    required bool framingStale,
  }) => ref
      .read(panelGeometryProvider.notifier)
      .settled(fraction: fraction, detent: detent, framingStale: framingStale);

  /// The single source of a detent's sheet fraction, so the sheet's snap sizes
  /// and the settle-detection loop can't disagree about what a detent means
  /// for a given entry. Defers to [PanelUxPolicy.fractionFor] except for a
  /// [PostDetailEntry] at medium, whose fraction is mode-dependent: content
  /// mode keeps the dynamic window (see [_contentFractionForEntry]), regular
  /// mode takes the policy's flat one.
  double _fractionFor(PanelDetent d, PanelEntry? top) {
    final policy = ref.read(panelUxPolicyProvider);
    if (d == PanelDetent.medium && top is PostDetailEntry) {
      final mode = ref.read(postDetailModeProvider(pagingSessionFor(top)));
      if (mode == PostDetailMode.content) {
        return _contentFractionForEntry(
          top,
          policy: policy,
          screenWidth: MediaQuery.of(context).size.width,
          screenHeight: MediaQuery.of(context).size.height,
        );
      }
    }
    return policy.fractionFor(d);
  }

  /// The content-mode sheet fraction for [entry]. A photo takes the
  /// width-derived window; a text post takes its measured body height
  /// (attribution row and padding included), clamped between the policy's text
  /// floor and that photo window, so it never opens taller than a photo would.
  /// Returns the floor while the post body is still unresolved and no height
  /// can be measured.
  double _contentFractionForEntry(
    PostDetailEntry entry, {
    required PanelUxPolicy policy,
    required double screenWidth,
    required double screenHeight,
  }) {
    final photoFraction = screenWidth * policy.contentAspect / screenHeight;
    if (entry.hasPhoto) return photoFraction;

    final loaded = ref.read(postsPagedProvider).value;
    final post = loaded?.posts.where((p) => p.id == entry.postId).firstOrNull;
    if (post == null) return policy.contentTextMinFraction;

    final style =
        Theme.of(context).textTheme.bodyLarge ?? kContentTextFallbackStyle;
    return contentTextFraction(
      body: post.body,
      style: style,
      screenWidth: screenWidth,
      screenHeight: screenHeight,
      policy: policy,
      photoFraction: photoFraction,
    );
  }

  double _fractionForCurrentDetent() {
    final stack = ref.read(panelStackProvider);
    return _fractionFor(
      ref.read(panelDetentProvider),
      stack.isEmpty ? null : stack.last,
    );
  }

  /// Steps the sheet down to the policy's landing detent and hands the map
  /// back, rather than ignoring the tap. Re-derives the top entry and detent
  /// instead of trusting the tap policy snapshot, since the handler can fire
  /// after a stack or detent change invalidates it.
  Future<void> mapTapYield() async {
    final stack = ref.read(panelStackProvider);
    if (stack.isEmpty) return;
    final top = stack.last;
    final policy = ref.read(panelUxPolicyProvider);
    final detent = ref.read(panelDetentProvider);
    final rawTarget = policy.mapTapYield(top.anchorMode, detent);
    if (rawTarget == null) return;
    // The policy's yield target is a cross-surface constant a narrow-detent
    // entry may not support, so it clamps to the nearest supported detent
    // below.
    final target = policy.clampDetent(rawTarget, top.supportedDetents);

    await _animateAndSettle(target, top);
  }

  /// Moves the sheet to [target] for every programmatic path (yield, push,
  /// paging-at-content, a detent request), awaiting the sheet's own animation
  /// before flipping panelDetentProvider.
  ///
  /// The order matters: PostCard reads panelDetentProvider to choose between
  /// two structurally different ListViews, and settling first swaps that
  /// structure out from under the sheet's controller mid-animation, stalling
  /// `DraggableScrollableController.animateTo`.
  Future<void> _animateAndSettle(PanelDetent target, PanelEntry top) async {
    final fraction = _fractionFor(target, top);
    if (_sheetController.isAttached) {
      await _sheetController.animateTo(
        fraction,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
    if (!mounted) return;
    ref.read(panelDetentProvider.notifier).settle(target);
    // Always a re-placement, even onto the detent the sheet already rested
    // at: a push frames the entry that just landed there.
    _publishGeometry(target, fraction, framingStale: true);
  }

  /// `MapScreenTestHooks.settleToMedium`'s implementation: jumps the top
  /// panel entry to its medium detent rather than animating -- callers run
  /// inside `tester.runAsync`, where frames aren't pumped and an awaited
  /// `animateTo` would never advance. The camera reframe is native, so it
  /// runs either way.
  Future<void> settleTopToMedium() async {
    final stack = ref.read(panelStackProvider);
    if (stack.isEmpty) return;
    final fraction = _fractionFor(PanelDetent.medium, stack.last);
    if (_sheetController.isAttached) {
      _sheetController.jumpTo(fraction);
    }
    ref.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
    _publishGeometry(PanelDetent.medium, fraction, framingStale: true);
  }

  /// Live-updates the sheet's size as the pull tab is dragged, converting
  /// the frame's pixel delta with the same [DraggableScrollableController]
  /// pixel↔size math a direct sheet drag uses internally. Wired straight to
  /// the controller, so it moves the sheet from any list scroll position —
  /// unlike the list's own scroll-edge handoff, which only engages once the
  /// list is scrolled to its top.
  void _onGrabberDragUpdate(double deltaDy) {
    if (!_sheetController.isAttached) return;
    final target =
        (_sheetController.size - _sheetController.pixelsToSize(deltaDy)).clamp(
          0.0,
          1.0,
        );
    _sheetController.jumpTo(target);
  }

  /// Snaps to the nearest supported detent on release: [DraggableScrollableController.jumpTo]
  /// leaves `hasDragged` false, so the sheet's own built-in snap never fires
  /// for this gesture. Picks the nearest of the top entry's supported
  /// detents by fraction distance and lands on it via [_animateAndSettle],
  /// the same landing path every other programmatic sheet move uses.
  void _onGrabberDragEnd() {
    if (!_sheetController.isAttached) return;
    final stack = ref.read(panelStackProvider);
    if (stack.isEmpty) return;
    final top = stack.last;
    final current = _sheetController.size;

    var nearest = top.supportedDetents.first;
    var nearestDistance = (_fractionFor(nearest, top) - current).abs();
    for (final detent in top.supportedDetents.skip(1)) {
      final distance = (_fractionFor(detent, top) - current).abs();
      if (distance < nearestDistance) {
        nearest = detent;
        nearestDistance = distance;
      }
    }
    _animateAndSettle(nearest, top);
  }

  /// Sets the camera focal point for the entry revealed on top of the stack,
  /// shared by the panel-stack listener's push and pop branches so the mapping
  /// can't drift between them.
  ///
  /// [preservePrimaryId] carries the outgoing focus's primaryId into a
  /// revealed [ClusterEntry] instead of clearing it. Only pops set it, and it
  /// only preserves anything when a [PostDetailEntry] was popped, the sole
  /// setter of primaryId. It reads [mapFocusProvider] live rather than
  /// tracking a duplicate field, so a pop preserves whichever sibling paging
  /// last left on screen (see PostDetailPanel._onCardChanged).
  void _applyRevealedFocus(PanelEntry entry, {bool preservePrimaryId = false}) {
    switch (entry) {
      case ClusterEntry(
        :final leaderLat,
        :final leaderLng,
        :final centroidLat,
        :final centroidLng,
        :final extentMetres,
      ):
        final preservedId = preservePrimaryId
            ? ref.read(mapFocusProvider).primaryId
            : null;
        ref
            .read(mapFocusProvider.notifier)
            .centreOnPosition(
              centroidLat ?? leaderLat,
              centroidLng ?? leaderLng,
              extentMetres: extentMetres,
              postId: preservedId,
            );
      case PostDetailEntry(:final lat, :final lng, :final postId):
        ref
            .read(mapFocusProvider.notifier)
            .centreOnPosition(lat, lng, postId: postId);
      case ProfileEntry() || UserProfileEntry():
        final pos = ref.read(locationProvider).value;
        if (pos != null) {
          ref
              .read(mapFocusProvider.notifier)
              .centreOnPosition(pos.latitude, pos.longitude);
        }
      case AuthGateEntry() ||
          FriendsEntry() ||
          DraftsEntry() ||
          RecentlyDeletedEntry() ||
          EditProfileEntry() ||
          UserSearchEntry():
        ref.read(mapFocusProvider.notifier).clear();
      case CreatePostEntry():
        break; // director drives the pin/compose camera; no focal point here
    }
  }

  /// The sheet's reactions to the app's state, registered once at mount
  /// (see `_MapScreenState.initState`) in the order they must run in.
  void _registerListeners() {
    // The focal point moving re-frames against whatever geometry the sheet
    // is holding — the same geometry a settle publishes, so both reach the
    // camera by one route.
    final focalSubscription = ref.listenManual(mapDirectorProvider, (
      prev,
      director,
    ) {
      if (director.focalLat != null &&
          director.focalLng != null &&
          (director.focalLat != prev?.focalLat ||
              director.focalLng != prev?.focalLng ||
              director.focalExtentMetres != prev?.focalExtentMetres)) {
        _publishGeometry(
          ref.read(panelDetentProvider),
          _fractionForCurrentDetent(),
          framingStale: true,
        );
      }
    });

    // Camera choreography: a push applies the new top's focal point; a pop
    // re-applies the *revealed* entry's focal point (drilling out must land
    // back where that level was looking) and popping to empty clears focus
    // entirely. Only push settles the sheet to the entry's own detent — a pop
    // reveals an entry that's already showing at whatever detent it was left
    // at.
    final pushPopSubscription = ref.listenManual(
      panelStackProvider.select((s) => s.length),
      (prev, curr) {
        final prevLength = prev ?? 0;
        if (curr == prevLength) return;
        final stack = ref.read(panelStackProvider);

        if (curr < prevLength) {
          if (stack.isEmpty) {
            ref.read(mapFocusProvider.notifier).clear();
          } else {
            _applyRevealedFocus(stack.last, preservePrimaryId: true);
          }
          return;
        }

        if (stack.isEmpty) return;
        final top = stack.last;
        if (top case CreatePostEntry(:final draft) when draft != null) {
          // Edit-draft: seed provider; director picks up focal from createPost coords.
          ref.read(composeProvider.notifier).beginEdit(draft);
        }
        if (top is CreatePostEntry) {
          // Seeds the preview's live caption from whatever composeProvider
          // already holds -- the draft's own body just above, or a fresh
          // create's carried-over body from an earlier adjust-pin round trip.
          widget.placement.composeBody.value = ref.read(composeProvider).body;
        }
        _applyRevealedFocus(top);

        final policy = ref.read(panelUxPolicyProvider);
        final remembered = ref.read(panelDetentProvider);
        final target = top.honoursRememberedDetent
            ? policy.clampDetent(remembered, top.supportedDetents)
            : top.initialDetent;
        _animateAndSettle(target, top);
      },
    );

    // Paging within post detail (replaceTop) leaves stack length unchanged, so
    // the push-settle listener above never fires for it, yet a sibling can
    // need a different medium fraction. Deferred a frame because CardStack
    // keys PostCard by post id: paging mounts a fresh card and scrollable on
    // the next rebuild, and animating before that lands stalls the sheet's
    // ticker the same way [_animateAndSettle] guards against.
    final pagingSubscription = ref.listenManual(
      panelStackProvider.select((s) => s.isEmpty ? null : s.last),
      (prev, curr) {
        if (prev is! PostDetailEntry || curr is! PostDetailEntry) return;
        if (prev.postId == curr.postId) return;
        if (ref.read(panelDetentProvider) != PanelDetent.medium) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_sheetController.isAttached) return;
          _sheetController.animateTo(
            _fractionFor(PanelDetent.medium, curr),
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          );
        });
      },
    );

    // A panel surface's bid to move the sheet to a specific detent, e.g. the
    // content-detent action bar asking for room to read comments. Uses the
    // yield path's animate mechanism, clamped to the top entry's supported
    // detents the same way a yield target is.
    final detentRequestSubscription = ref.listenManual(
      panelDetentRequestProvider,
      (_, requested) {
        if (requested == null) return;
        final stack = ref.read(panelStackProvider);
        if (stack.isEmpty) {
          ref.read(panelDetentRequestProvider.notifier).clear();
          return;
        }
        final top = stack.last;
        final policy = ref.read(panelUxPolicyProvider);
        final target = policy.clampDetent(requested, top.supportedDetents);
        ref.read(panelDetentRequestProvider.notifier).clear();
        _animateAndSettle(target, top);
      },
    );

    final emptiedSubscription = ref.listenManual(
      panelStackProvider.select((s) => s.isEmpty),
      (_, isEmpty) {
        if (!isEmpty) return;
        ref.read(panelGeometryProvider.notifier).emptied();
      },
    );

    _subscriptions.addAll([
      focalSubscription,
      pushPopSubscription,
      pagingSubscription,
      detentRequestSubscription,
      emptiedSubscription,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final panelStack = ref.watch(panelStackProvider);

    return Stack(
      children: [
        if (panelStack.isNotEmpty && panelStack.last is AuthGateEntry)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => ref.read(panelStackProvider.notifier).pop(),
              child: const ColoredBox(color: Color(0x80000000)),
            ),
          ),
        if (panelStack.isNotEmpty)
          Positioned.fill(
            // Stable key so the sheet stays one element when the gate's scrim
            // sibling toggles — otherwise the index shift rebuilds the sheet
            // and double-attaches the shared _sheetController.
            key: const ValueKey('panel-sheet'),
            child: _buildDraggablePanel(panelStack.last),
          ),
      ],
    );
  }

  Widget _buildDraggablePanel(PanelEntry top) {
    final policy = ref.read(panelUxPolicyProvider);
    // The whole screen, keyboard included: a panel holds its height while
    // the keyboard is up. Whatever must clear the keyboard pads itself.
    final screenHeight = MediaQuery.of(context).size.height;
    double fractionOf(PanelDetent d) => _fractionFor(d, top);

    final remembered = ref.read(panelDetentProvider);
    final initialDetent = top.honoursRememberedDetent
        ? policy.clampDetent(remembered, top.supportedDetents)
        : top.initialDetent;

    final snapSizes = top.supportedDetents
        .where((d) => d != top.supportedDetents.last)
        .map(fractionOf)
        .toList();

    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: fractionOf(initialDetent),
      minChildSize: 0.0,
      maxChildSize: fractionOf(top.supportedDetents.last),
      snap: true,
      snapSizes: snapSizes,
      builder: (context, scrollController) => LayoutBuilder(
        builder: (context, constraints) {
          // Below its smallest detent the sheet is mid-dismissal: content holds
          // that detent's layout and clips, so fixed-height rows don't overflow
          // while collapsing. Per-entry, since post detail's content detent
          // must not be forced up to medium.
          final floorPx = fractionOf(top.supportedDetents.first) * screenHeight;
          final height = max(constraints.maxHeight, floorPx);
          return ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: 0,
              maxHeight: height,
              child: SizedBox(
                height: height,
                child: PanelRegion(
                  scrollController: scrollController,
                  builder: _panelEntry,
                  onGrabberDragUpdate: _onGrabberDragUpdate,
                  onGrabberDragEnd: _onGrabberDragEnd,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _panelEntry(
    BuildContext context,
    PanelEntry entry,
    ScrollController? scrollController,
  ) {
    final myId = ref.read(authProvider).account?.userId ?? '';
    return switch (entry) {
      AuthGateEntry(:final reason, :final isSessionExpired) => GuestGate(
        reason: reason,
        isSessionExpired: isSessionExpired,
        scrollController: scrollController,
      ),
      FriendsEntry() => FriendsScreen(scrollController: scrollController),
      UserSearchEntry() => UserSearchScreen(scrollController: scrollController),
      DraftsEntry() => DraftsScreen(scrollController: scrollController),
      RecentlyDeletedEntry() => RecentlyDeletedScreen(
        scrollController: scrollController,
      ),
      EditProfileEntry() => EditProfileScreen(
        scrollController: scrollController,
      ),
      ProfileEntry() => UserProfileScreen(
        userId: myId,
        scrollController: scrollController,
      ),
      UserProfileEntry(:final userId) => UserProfileScreen(
        userId: userId,
        scrollController: scrollController,
      ),
      ClusterEntry(:final memberIds, :final lat, :final lng) => ClusterPanel(
        memberIds: memberIds,
        lat: lat,
        lng: lng,
        scrollController: scrollController,
      ),
      PostDetailEntry entry => PostDetailPanel(
        entry: entry,
        scrollController: scrollController,
      ),
      CreatePostEntry(:final draft) => ComposeFormPanel(
        draft: draft,
        scrollController: scrollController,
        placement: widget.placement,
      ),
    };
  }
}
