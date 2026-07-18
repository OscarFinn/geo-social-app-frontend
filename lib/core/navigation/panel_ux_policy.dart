import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Who owns attention while a panel is up. Detents are band contracts — each
/// is defined by what must remain visible above the sheet (see
/// `docs/ux-guidelines.md` §3); the fraction is a derived tunable owned by
/// [PanelUxPolicy], never by this enum.
enum PanelDetent {
  /// Pure content glance: a fixed-aspect window showing the whole post and
  /// nothing about the discussion — no header, body chrome, action bar,
  /// comments, or comment input. The map is fully live underneath, which is
  /// the point of the detent.
  content,

  /// Attention shared: the map band above the sheet stays genuinely usable.
  medium,

  /// Panel owns attention: the map is a context strip keeping the focal
  /// cluster legible.
  large,

  /// Reading: the map band is zero; the sheet rises to the top safe-area
  /// inset but stays a sheet. Post-detail content only.
  full,
}

/// What a panel is about, spatially — declared per entry, interpreted by the
/// policy and the map director.
enum AnchorMode {
  /// No spatial subject (friends, drafts, search): the map stays plain browse.
  free,

  /// About a place: the camera centres the entry's focal point in the band.
  anchored,

  /// The surface redefines the map as a diagram for its flow (cluster drill,
  /// compose pin): the camera is part of the diagram, pan is meaningless.
  scene,
}

/// Where the remembered detent applies when a new entry opens.
enum DetentMemoryScope { global, perEntryType }

/// The app-wide interaction contract for panels — the single source of truth
/// described in `docs/ux-guidelines.md`. Cross-surface rules only: anything
/// true of a single entry is a fact declared on that entry, not a field here.
/// All values are constructor-settable tunables; tests inject explicit ones.
class PanelUxPolicy {
  const PanelUxPolicy({
    this.contentAspect = 1.0,
    this.mediumFraction = 0.5,
    this.largeFraction = 0.75,
    this.backButtonMinDepth = 2,
    this.showGrabber = true,
    this.panLiveDetents = const {PanelDetent.content, PanelDetent.medium},
    this.mapTapYieldTarget = PanelDetent.medium,
    this.detentMemory = DetentMemoryScope.global,
    this.chromeScrimOpacity = 0.4,
    this.contentTextMinFraction = 0.18,
  });

  /// Height/width ratio of the [PanelDetent.content] window — 1.0 is a
  /// square. Paired with the live screen width at the host to derive the
  /// sheet fraction, the same way [PanelDetent.full] is paired with the top
  /// safe-area inset.
  final double contentAspect;

  /// Sheet fraction at [PanelDetent.medium] — the "map band stays usable"
  /// contract, ≈ half the screen.
  final double mediumFraction;

  /// Sheet fraction at [PanelDetent.large] — the "map is a context strip"
  /// contract, ≈ a quarter-screen strip left visible.
  final double largeFraction;

  /// Stack depth at which the floating back button appears.
  final int backButtonMinDepth;

  /// Whether the grabber pill renders at the sheet's top edge.
  final bool showGrabber;

  /// Detents at which map pan/zoom gestures stay live on free/anchored
  /// surfaces. Scene surfaces disable pan at every detent regardless.
  final Set<PanelDetent> panLiveDetents;

  /// Where a map tap sends the sheet when tapped at a detent whose gestures
  /// are not live — the yielding law's landing detent.
  final PanelDetent mapTapYieldTarget;

  final DetentMemoryScope detentMemory;

  /// Fill opacity of floating chrome circles — the §6 scrim treatment, tuned
  /// on device over photos.
  final double chromeScrimOpacity;

  /// Floor for a text post's measured content-detent fraction (§3) — a very
  /// short body still opens to a window this tall rather than collapsing
  /// toward zero. The ceiling is the photo window's own fraction, not a
  /// tunable: text never opens taller than a photo would.
  final double contentTextMinFraction;

  /// Resolves a detent to a sheet fraction. [PanelDetent.full] is not a fixed
  /// fraction but "screen minus the top safe-area inset", and
  /// [PanelDetent.content] is not a fixed fraction but "[contentAspect] times
  /// the screen width" — both need the current geometry rather than a bare
  /// const, so a screen shape that would make either wrong can never pass
  /// silently.
  double fractionFor(
    PanelDetent detent, {
    required double screenWidth,
    required double screenHeight,
    required double topInset,
  }) => switch (detent) {
    PanelDetent.content => screenWidth * contentAspect / screenHeight,
    PanelDetent.medium => mediumFraction,
    PanelDetent.large => largeFraction,
    PanelDetent.full => (screenHeight - topInset) / screenHeight,
  };

  bool showsBack(int stackDepth) => stackDepth >= backButtonMinDepth;

  /// Clamps a remembered detent to an entry's supported set: kept when
  /// supported, otherwise the nearest supported detent below it, otherwise
  /// the smallest supported (so full-detent reading never leaks into a
  /// cluster list, and a too-small memory rises to the entry's floor).
  PanelDetent clampDetent(
    PanelDetent remembered,
    List<PanelDetent> supported,
  ) {
    assert(supported.isNotEmpty);
    if (supported.contains(remembered)) return remembered;
    final below = supported.where((d) => d.index < remembered.index);
    if (below.isNotEmpty) return below.last;
    return supported.first;
  }

  /// Whether map pan/zoom gestures are live under a top entry with [mode] at
  /// [detent]. Scene surfaces disable them at every detent — the yielding
  /// law's one exemption; free/anchored follow [panLiveDetents].
  bool mapGesturesLive(AnchorMode mode, PanelDetent detent) =>
      mode != AnchorMode.scene && panLiveDetents.contains(detent);

  /// The detent a bare-map tap sends the sheet to under [mode] at [detent] —
  /// the yielding law. Null means no yield: gestures are already live, the
  /// surface is a scene (taps are scene actions, not attention bids), or the
  /// yield would not step the sheet down.
  PanelDetent? mapTapYield(AnchorMode mode, PanelDetent detent) {
    if (mode == AnchorMode.scene) return null;
    if (mapGesturesLive(mode, detent)) return null;
    if (detent.index <= mapTapYieldTarget.index) return null;
    return mapTapYieldTarget;
  }
}

final panelUxPolicyProvider = Provider<PanelUxPolicy>(
  (_) => const PanelUxPolicy(),
  name: 'panelUxPolicy',
);
