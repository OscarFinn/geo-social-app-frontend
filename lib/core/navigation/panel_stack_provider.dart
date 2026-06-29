import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/navigation/panel_height_provider.dart';

// ── PanelEntry ──────────────────────────────────────────────────────────────
//
// One screen on the panel stack — the *navigational* history rendered over the
// persistent map. Spatial view-state (zoom bin, pan, card swipe) is NOT modelled
// here; it lives inside each entry's widget. Only discrete drills (open a post,
// open a profile) are stack entries — see §1 of docs/panels_and_screens_plan.md.

sealed class PanelEntry {
  const PanelEntry();

  /// The heights this entry snaps to, ordered small→large. The DSS uses these
  /// as snap points; swiping down steps through them before dismissing.
  /// Override to opt into additional heights (e.g. [small, large]).
  List<PanelHeight> get supportedHeights => const [PanelHeight.large];

  /// The height to open at when there's no remembered detent to honour.
  /// Defaults to the largest supported height; override when an entry must
  /// always open small regardless of where the last panel settled (e.g. the
  /// create-post peek — `panelHeightProvider` defaults to `large`, so without
  /// this override a fresh create would skip the peek on a cold start).
  PanelHeight get initialHeight => supportedHeights.last;

  /// Whether a fresh push should reopen at the user's last-remembered detent
  /// (if supported) rather than always starting at [initialHeight]. False
  /// for flows where the open height is itself a meaningful step — e.g. the
  /// create-post peek must show the pin-placement step first even if the
  /// user last left some other panel at the compose-equivalent height.
  bool get honoursRememberedHeight => true;

  /// When true the sheet cannot be dragged at all — used for entries whose
  /// internal gestures (e.g. card swipes) conflict with the sheet drag.
  /// Dismiss is via the entry's own close action only.
  bool get heightLocked => false;
}

/// The current user's own profile.
class ProfileEntry extends PanelEntry {
  const ProfileEntry();

  @override
  bool operator ==(Object other) => other is ProfileEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// Another user's profile.
class UserProfileEntry extends PanelEntry {
  const UserProfileEntry(this.userId);

  final String userId;

  @override
  bool operator ==(Object other) =>
      other is UserProfileEntry && other.userId == userId;

  @override
  int get hashCode => Object.hash(runtimeType, userId);
}

/// The friends list (friends + requests).
class FriendsEntry extends PanelEntry {
  const FriendsEntry();

  @override
  bool operator ==(Object other) => other is FriendsEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// The current user's drafts.
class DraftsEntry extends PanelEntry {
  const DraftsEntry();

  @override
  bool operator ==(Object other) => other is DraftsEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// The current user's recently-deleted posts.
class RecentlyDeletedEntry extends PanelEntry {
  const RecentlyDeletedEntry();

  @override
  bool operator ==(Object other) => other is RecentlyDeletedEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// Edit the current user's profile.
class EditProfileEntry extends PanelEntry {
  const EditProfileEntry();

  @override
  bool operator ==(Object other) => other is EditProfileEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// User search for sending friend requests.
class UserSearchEntry extends PanelEntry {
  const UserSearchEntry();

  @override
  bool operator ==(Object other) => other is UserSearchEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// A drilled-into cluster's member posts (list ↔ card). Identified by its seed
/// id — re-tapping the same cluster is a no-op. [memberIds] + [lat]/[lng] are the
/// load arguments, carried so the panel can fetch the posts on mount.
class ClusterEntry extends PanelEntry {
  // Card swipe gestures conflict with the sheet drag, so the sheet is locked
  // at large. Dismiss is via the panel's own close button.
  @override
  bool get heightLocked => true;
  const ClusterEntry({
    required this.seedId,
    required this.memberIds,
    required this.lat,
    required this.lng,
    required this.seedLat,
    required this.seedLng,
    required this.openBin,
  });

  final String seedId;
  final List<String> memberIds;
  /// User's position — passed to [pagedPostsProvider] for distance ordering.
  final double lat;
  final double lng;
  /// Geographic centre of the cluster (the seed's lat/lng) — used for camera focus.
  final double seedLat;
  final double seedLng;
  /// Zoom bin the map was at when this cluster was tapped. The scene renders
  /// [openBin + 1] clusters while this entry is active.
  final int openBin;

  // Identity is seedId-only: re-tapping the same cluster stays a no-op and
  // preserves the original openBin.
  @override
  bool operator ==(Object other) =>
      other is ClusterEntry && other.seedId == seedId;

  @override
  int get hashCode => Object.hash(runtimeType, seedId);
}

/// Auth gate — shown over the current surface when a guest triggers a
/// write action or tries to reach an auth-only destination. Opens at the
/// small detent; the host draws a scrim behind it to hold focus. Dismiss
/// is `panelStackProvider.pop()` and leaves whatever was underneath intact.
///
/// All [AuthGateEntry] instances are equal so re-raising the gate while it's
/// already on top is a no-op (panelStackProvider.push guards this).
class AuthGateEntry extends PanelEntry {
  const AuthGateEntry({required this.reason, this.isSessionExpired = false});

  final String reason;

  /// When true the gate's copy changes to "session expired" and the primary
  /// action goes to the log-in tab rather than sign-up.
  final bool isSessionExpired;

  @override
  List<PanelHeight> get supportedHeights => const [PanelHeight.small];

  @override
  PanelHeight get initialHeight => PanelHeight.small;

  @override
  bool get honoursRememberedHeight => false;

  @override
  bool operator ==(Object other) => other is AuthGateEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// The create-post compose panel. Always opens at the compose (large) detent —
/// there is no compact peek since the pill handles the pre-compose stage.
/// [draft] null = fresh create (pin already placed via pill); non-null =
/// edit the supplied draft in the same compose UI.
class CreatePostEntry extends PanelEntry {
  const CreatePostEntry({this.draft});

  final Post? draft;

  @override
  List<PanelHeight> get supportedHeights => const [PanelHeight.large];

  @override
  PanelHeight get initialHeight => PanelHeight.large;

  @override
  bool get honoursRememberedHeight => false;

  @override
  bool operator ==(Object other) =>
      other is CreatePostEntry && other.draft?.id == draft?.id;

  @override
  int get hashCode => Object.hash(runtimeType, draft?.id);
}

// ── PanelStackNotifier ──────────────────────────────────────────────────────
//
// The single source of truth for what is shown over the map. Empty = browse
// (no panel). All push/pop logic is pure so it's unit-testable without widgets;
// the declarative Navigator and the map-screen PopScope are dumb reflectors of
// this state.

class PanelStackNotifier extends Notifier<List<PanelEntry>> {
  @override
  List<PanelEntry> build() => const [];

  /// Drill into a new screen. Re-pushing the current top is a no-op (re-tapping
  /// the thing you're already on); pushing an entry equal to a *deeper* one is
  /// allowed — that's genuine A → B → A history.
  void push(PanelEntry entry) {
    if (state.isNotEmpty && state.last == entry) return;
    state = [...state, entry];
  }

  /// Back one level. No-op on an empty stack.
  void pop() {
    if (state.isEmpty) return;
    state = state.sublist(0, state.length - 1);
  }

  /// Close the panel entirely (back to browse).
  void collapse() {
    if (state.isEmpty) return;
    state = const [];
  }
}

final panelStackProvider =
    NotifierProvider<PanelStackNotifier, List<PanelEntry>>(
  PanelStackNotifier.new,
  name: 'panelStack',
);
