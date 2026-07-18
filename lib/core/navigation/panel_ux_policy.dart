import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Who owns attention while a panel is up. Detents are band contracts — each
/// is defined by what must remain visible above the sheet (see
/// `docs/ux-guidelines.md` §3); the fraction is a derived tunable owned by
/// [PanelUxPolicy], never by this enum.
enum PanelDetent {
  /// Attention shared: the map band above the sheet stays genuinely usable.
  medium,

  /// Panel owns attention: the map is a context strip keeping the focal
  /// cluster legible.
  large,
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
    this.panLiveDetents = const {PanelDetent.medium},
    this.mapTapYieldTarget = PanelDetent.medium,
    this.detentMemory = DetentMemoryScope.global,
    this.chromeScrimOpacity = 0.4,
    this.contentTextMinFraction = 0.18,
  });

  /// Height/width ratio of post detail's medium-content-mode window — 1.0 is
  /// a square. Paired with the live screen width at the host (map_screen.dart)
  /// to derive the sheet fraction for a photo post in content mode.
  final double contentAspect;

  /// Sheet fraction at [PanelDetent.medium] — the "map band stays usable"
  /// contract, ≈ half the screen. Post detail's own medium fraction is
  /// per-entry (see map_screen.dart `_fractionFor`) rather than this flat
  /// value, since content mode there is a dynamic window, not a fixed band.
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
  /// are not live — the yielding law's landing detent. Every entry now
  /// supports medium, so [clampDetent] never needs to step this target down
  /// further, but the clamp stays in the yield path as a quiet safety net.
  final PanelDetent mapTapYieldTarget;

  final DetentMemoryScope detentMemory;

  /// Fill opacity of floating chrome circles — the §6 scrim treatment, tuned
  /// on device over photos.
  final double chromeScrimOpacity;

  /// Floor for a text post's measured medium-content-mode fraction (§3) — a
  /// very short body still opens to a window this tall rather than
  /// collapsing toward zero. The ceiling is the photo window's own fraction,
  /// not a tunable: text never opens taller than a photo would.
  final double contentTextMinFraction;

  /// Resolves a detent to a sheet fraction — both remaining detents are flat
  /// tunables. Post detail's medium fraction is a per-entry exception (a
  /// dynamic content-mode window or this same flat value in regular mode)
  /// computed by map_screen.dart's `_fractionFor`, not by this method.
  double fractionFor(PanelDetent detent) => switch (detent) {
    PanelDetent.medium => mediumFraction,
    PanelDetent.large => largeFraction,
  };

  bool showsBack(int stackDepth) => stackDepth >= backButtonMinDepth;

  /// Clamps a remembered detent to an entry's supported set: kept when
  /// supported, otherwise the nearest supported detent below it, otherwise
  /// the smallest supported (so a too-small memory rises to the entry's
  /// floor).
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
