/// Frame-cadence marker overlay: paints [MarkerOverlayModel]'s ground dots,
/// connectors and cards at their projected screen position every engine
/// tick, off [MapPatinaState.projections] alone — no provider, no rebuild, no
/// `setState` on this path (`marker_overlay_model.dart` is the
/// content-cadence side). Depth order and priority fade are resolved fresh
/// each tick too; a marker's join/leave fade runs on its own timer, since it
/// has to keep animating through the idle ticks the projections stream
/// itself goes quiet on.
library;

import 'dart:typed_data' show Float64List;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/widgets.dart';
import 'package:map_patina/map_patina.dart' show MapView, MarkerProjection;

import 'package:geo_social/core/engines/map_render/priority_window.dart'
    show PriorityWindow;
import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show GroundToScreen;
import 'package:geo_social/core/engines/mercator.dart'
    show mercatorXFraction, mercatorYFraction;
import 'package:geo_social/core/engines/map_render/scene_marker.dart'
    show MarkerForm, TextMarker;
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/core/observability/reload_probe.dart';
import 'package:geo_social/core/observability/settle_profile.dart'
    show ProjectionPairing, settleProfiler;

import 'marker_card.dart';
import 'marker_connector_path.dart';
import 'marker_overlay_model.dart';
import '../map_layer_style.dart';
import '../marker/marker_style.dart';

/// Screen-space margin outside the canvas a projected dot still counts as
/// visible — generous enough that a dot mid-cross at the viewport edge
/// doesn't pop out one frame early. Tunable.
const double kMarkerDotCullMarginPx = 24.0;

/// Screen-px lift of a card above its centroid anchor. No per-platform
/// divisor needed: this overlay's projections are already uniform logical px
/// on both platforms. Device-tuning knob.
const double kMarkerCardFloatPx = 32.0;

/// Screen-space margin outside the canvas a card's centroid anchor still
/// counts as visible. Wider than [kMarkerDotCullMarginPx]: a card spans
/// outward from its anchor in every direction (sideways to centre itself,
/// upward by its own height plus [kMarkerCardFloatPx]), so an anchor just
/// past the dot's margin can still have card pixels on screen. Tunable.
const double kMarkerCardCullMarginPx = 140.0;

/// Screen-height fraction a marker's card frame may overhang
/// [PriorityWindow]'s band before [priorityOpacityFor] reaches
/// [kMarkerFadeFloorOpacity]. Ported from the old content-cadence fade
/// ramp's tunable of the same role.
const double kMarkerFadeFalloffScreenFraction = 0.15;

/// Opacity floor [priorityOpacityFor] never drops below. Ported alongside
/// [kMarkerFadeFalloffScreenFraction].
const double kMarkerFadeFloorOpacity = 0.15;

/// How long a marker's join or leave fade takes. Tunable.
const Duration kMarkerAppearanceFadeDuration = Duration(milliseconds: 200);

/// Eases a newly joined marker in. Tunable.
const Curve kMarkerAppearanceFadeInCurve = Curves.easeOut;

/// Eases a leaving marker out. Tunable.
const Curve kMarkerAppearanceFadeOutCurve = Curves.easeIn;

const _priorityWindow = PriorityWindow();

/// Default for [MarkerGroundPainter.now]/[MarkerFlowDelegate.now] — a
/// top-level tear-off so it stays a valid constant default-parameter value.
Duration _zeroNow() => Duration.zero;

/// The engine's own pose+ground-quad, exactly as `MapPatinaState.view`
/// publishes it — no separate inset input, since the full-viewport quad
/// already reflects whatever insets are applied. Only [LeavingMarker]s are
/// positioned from it — see [LeavingMarker.cardAnchorAt].
typedef LiveCamera = MapView;

/// Reads the current [LiveCamera] — null before the engine mounts, or before
/// its first pose tick. A closure rather than a listenable: the fade ticker
/// already repaints every frame a leaver animates through, so this only ever
/// has to be readable at paint time, never to trigger a paint of its own.
typedef LiveCameraReader = LiveCamera? Function();

/// [liveProjectionFor]'s memo: the engine hands back the same [MapView]
/// instance for an unmoved camera (see `MapPatinaState.view`'s own doc), so
/// keying on that identity turns a refit into a no-op on every repaint a
/// still-fading leaver drives while the camera itself sits still.
class LiveSolverCache {
  MapView? _view;
  Size? _size;
  GroundToScreen? _solver;
}

/// [read]'s current camera as a [GroundToScreen] fitted over a [size]
/// viewport, or null when there is no live camera (or no laid-out viewport)
/// to build one from. Shared by [MarkerGroundPainter] and [MarkerFlowDelegate]
/// so a fading card and its own connector and dot can never be projected
/// differently. [cache], when supplied, skips the fit entirely once neither
/// the engine's view nor the viewport size has changed since the last call.
GroundToScreen? liveProjectionFor(
  LiveCameraReader? read,
  Size size, [
  LiveSolverCache? cache,
]) {
  if (read == null || size.isEmpty) return null;
  final view = read();
  if (view == null) return null;
  if (cache != null && identical(view, cache._view) && size == cache._size) {
    return cache._solver;
  }
  final quad = view.quad;
  final solver = GroundToScreen.fromViewQuad(
    [
      (
        mx: mercatorXFraction(quad.topLeftLng),
        my: mercatorYFraction(quad.topLeftLat),
      ),
      (
        mx: mercatorXFraction(quad.topRightLng),
        my: mercatorYFraction(quad.topRightLat),
      ),
      (
        mx: mercatorXFraction(quad.bottomLeftLng),
        my: mercatorYFraction(quad.bottomLeftLat),
      ),
      (
        mx: mercatorXFraction(quad.bottomRightLng),
        my: mercatorYFraction(quad.bottomRightLat),
      ),
    ],
    width: size.width,
    height: size.height,
  );
  if (cache != null) {
    cache._view = view;
    cache._size = size;
    cache._solver = solver;
  }
  return solver;
}

/// Stand-in for a tick that published no positions at all, so a painter can
/// still walk its [LeavingMarker]s — which never read this buffer — instead
/// of abandoning the whole pass. Every index lookup against it culls.
final Float64List _noProjections = Float64List(0);

/// The ground pair [points] holds at point index [pointIdx] — the (lng, lat)
/// a projections buffer's own pair at that index was computed from, kept when
/// a marker leaves so it can still be projected afterwards.
({double lat, double lng})? _groundAt(Float64List points, int pointIdx) {
  final lngIdx = pointIdx * 2;
  final latIdx = lngIdx + 1;
  if (latIdx >= points.length) return null;
  return (lat: points[latIdx], lng: points[lngIdx]);
}

/// [entry]'s centroid pair from [projections], raw and unculled — null when
/// it's behind the camera (a NaN pair) or not yet covered by [projections]
/// (a content-cadence entry list racing a frame-cadence buffer mid-resize).
/// The one place that reads a centroid out of the buffer, so
/// [cardAnchorOffset], [connectorAnchorsFor] and [orderedPaintEntries] can
/// never disagree on what a centroid resolves to.
Offset? _centroidOffset(MarkerEntry entry, Float64List projections) {
  final lngIdx = entry.centroidIdx * 2;
  final latIdx = lngIdx + 1;
  if (latIdx >= projections.length) return null;
  final x = projections[lngIdx];
  final y = projections[latIdx];
  if (x.isNaN || y.isNaN) return null;
  return Offset(x, y);
}

/// Markers one parity sample compares. A divergence is a property of the
/// camera fit, not of any one marker, so a handful spread across the model
/// catches it as surely as walking every entry would. Tunable.
const int kParitySampleMarkers = 8;

/// Worst screen-pixel gap between the engine's own published position for a
/// marker and [solver]'s projection of the same ground point, over up to
/// [kParitySampleMarkers] entries spread across [model]. Zero when nothing
/// comparable is on screen. Measurement only — callers gate on
/// [MarkerProfiler.parityDue] so this never runs at frame cadence.
double worstParityPx(
  MarkerOverlayModel model,
  Float64List projections,
  GroundToScreen solver,
) {
  final entries = model.entries;
  if (entries.isEmpty) return 0;
  final step = (entries.length / kParitySampleMarkers).ceil();
  var worst = 0.0;
  for (var i = 0; i < entries.length; i += step) {
    final entry = entries[i];
    final engine = _centroidOffset(entry, projections);
    final ground = _groundAt(model.points, entry.centroidIdx);
    if (engine == null || ground == null) continue;
    final fitted = solver.project(
      mercatorXFraction(ground.lng),
      mercatorYFraction(ground.lat),
    );
    if (fitted == null) continue;
    final dx = fitted.sx - engine.dx;
    final dy = fitted.sy - engine.dy;
    final gap = ui.Offset(dx, dy).distance;
    if (gap > worst) worst = gap;
  }
  return worst;
}

/// [entry]'s seed pair from [projections], raw and unculled — the seed-side
/// counterpart of [_centroidOffset].
Offset? _rawSeedOffset(MarkerEntry entry, Float64List projections) {
  final lngIdx = entry.seedIdx * 2;
  final latIdx = lngIdx + 1;
  if (latIdx >= projections.length) return null;
  final x = projections[lngIdx];
  final y = projections[latIdx];
  if (x.isNaN || y.isNaN) return null;
  return Offset(x, y);
}

/// [_rawSeedOffset] filtered against [bounds] — the shared per-entry lookup
/// behind [visibleDotOffsets] and [connectorAnchorsFor]'s dot end, so the two
/// can never disagree on where a seed's dot sits.
Offset? _seedOffset(MarkerEntry entry, Float64List projections, Rect bounds) {
  final offset = _rawSeedOffset(entry, projections);
  if (offset == null) return null;
  return bounds.contains(offset) ? offset : null;
}

/// The on-screen offsets [model]'s dots paint at this frame: [projections]'
/// pair at each entry's [MarkerEntry.seedIdx], skipping a NaN pair (behind
/// camera), a pair [projections] doesn't (yet) cover (a content-cadence
/// entry list racing a frame-cadence buffer mid-resize), and any point
/// outside [canvasSize] padded by [kMarkerDotCullMarginPx]. Shared by
/// [MarkerGroundPainter] and its own tests so the two can never disagree on
/// what "visible" means.
///
/// Independent of [connectorAnchorsFor]: a dot's own visibility never
/// depends on its card's centroid being resolvable, so a marker whose
/// connector is culled (or whose card hasn't landed) still ties down to a
/// dot.
List<Offset> visibleDotOffsets(
  MarkerOverlayModel model,
  Float64List projections,
  Size canvasSize,
) {
  final bounds = Rect.fromLTWH(
    -kMarkerDotCullMarginPx,
    -kMarkerDotCullMarginPx,
    canvasSize.width + 2 * kMarkerDotCullMarginPx,
    canvasSize.height + 2 * kMarkerDotCullMarginPx,
  );
  final offsets = <Offset>[];
  for (final entry in model.entries) {
    final offset = _seedOffset(entry, projections, bounds);
    if (offset != null) offsets.add(offset);
  }
  return offsets;
}

/// This frame's card anchor for [entry]: [projections]' pair at its
/// [MarkerEntry.centroidIdx], or null when it's behind the camera (a NaN
/// pair), not yet covered by [projections] (a content-cadence entry list
/// racing a frame-cadence buffer mid-resize), or outside [bounds]. Shared by
/// [MarkerFlowDelegate] and its own tests so the two can never disagree on
/// what "visible" means.
Offset? cardAnchorOffset(
  MarkerEntry entry,
  Float64List projections,
  Rect bounds,
) {
  final offset = _centroidOffset(entry, projections);
  if (offset == null) return null;
  return bounds.contains(offset) ? offset : null;
}

/// [centroidRaw]/[seedRaw] (already resolved, e.g. by [_centroidOffset] and
/// [_rawSeedOffset], or frozen at the instant a marker left the model) as a
/// connector's two endpoints: the card's bottom-centre —
/// [kMarkerCardFloatPx] above the centroid, exactly where
/// [MarkerFlowDelegate] centres a card's own bottom edge — and the seed dot
/// itself. Null when either end is unresolved, or when both lie outside
/// [bounds] — a route anchored on only one end reads as a bug, not a partial
/// draw, but the connector survives if *either* end is inside [bounds]
/// since a long elbow can cross the visible canvas while both its own
/// endpoints sit outside it. That is a deliberate simplification, not a true
/// path/rect intersection — a connector strung between two distant
/// off-screen points can still be wrongly culled — accepted because
/// [bounds] already carries the generous card margin.
({Offset cardScreen, Offset groundScreen})? _connectorAnchorsFromRaw(
  Offset? centroidRaw,
  Offset? seedRaw,
  Rect bounds,
) {
  if (centroidRaw == null || seedRaw == null) return null;
  final cardScreen = Offset(
    centroidRaw.dx,
    centroidRaw.dy - kMarkerCardFloatPx,
  );
  final groundScreen = seedRaw;
  if (!bounds.contains(cardScreen) && !bounds.contains(groundScreen)) {
    return null;
  }
  return (cardScreen: cardScreen, groundScreen: groundScreen);
}

/// This frame's connector anchors for [entry] — see [_connectorAnchorsFromRaw].
/// Shared by [MarkerGroundPainter] and its own tests so the two can never
/// disagree on what "visible" means.
({Offset cardScreen, Offset groundScreen})? connectorAnchorsFor(
  MarkerEntry entry,
  Float64List projections,
  Rect bounds,
) => _connectorAnchorsFromRaw(
  _centroidOffset(entry, projections),
  _rawSeedOffset(entry, projections),
  bounds,
);

/// This tick's priority opacity for a marker of [form] anchored at
/// [anchor]: 1.0 while its card frame — [cardFrameSizeFor]'s size, centred
/// on [anchor] and lifted by [kMarkerCardFloatPx], exactly where
/// [MarkerFlowDelegate] places the card — sits fully inside
/// [PriorityWindow]'s band, ramping linearly down to [kMarkerFadeFloorOpacity]
/// as it overhangs the top or bottom edge, reaching the floor at
/// [kMarkerFadeFalloffScreenFraction] of [screenSize]'s height. A null
/// [anchor] (never resolved this tick) earns full opacity — the window
/// never saw the marker, so it is not the window's place to fade it.
/// [bypass] forces full opacity unconditionally, for a drill's markers,
/// where dimming would read as broken rather than deprioritised. Shared
/// verbatim by [MarkerFlowDelegate] and [MarkerGroundPainter] so a
/// card's fade and its own connector/dot's fade can never disagree.
double priorityOpacityFor(
  MarkerForm form,
  Offset? anchor,
  Size screenSize, {
  bool bypass = false,
}) {
  if (bypass) return 1.0;
  if (anchor == null) return 1.0;
  final frameSize = cardFrameSizeFor(form);
  final frameRect = Rect.fromLTWH(
    anchor.dx - frameSize.width / 2,
    anchor.dy - frameSize.height - kMarkerCardFloatPx,
    frameSize.width,
    frameSize.height,
  );
  final overhang = _priorityWindow.classify(frameRect, screenSize).overhang;
  if (overhang <= 0) return 1.0;
  final falloffPx = kMarkerFadeFalloffScreenFraction * screenSize.height;
  if (falloffPx <= 0 || overhang >= falloffPx) return kMarkerFadeFloorOpacity;
  return 1.0 - (1.0 - kMarkerFadeFloorOpacity) * (overhang / falloffPx);
}

/// A newly joined marker's appearance opacity at [now]: 0 the instant
/// [start] was recorded, 1 once [kMarkerAppearanceFadeDuration] has
/// elapsed, eased by [kMarkerAppearanceFadeInCurve] between — or a flat 1.0
/// when [start] is null, meaning this id was never tracked as a join
/// (present since before the last model change, or already settled and
/// pruned).
double joinAppearanceOpacity(Duration? start, Duration now) {
  if (start == null) return 1.0;
  final elapsed = now - start;
  if (elapsed >= kMarkerAppearanceFadeDuration) return 1.0;
  if (elapsed <= Duration.zero) return 0.0;
  return kMarkerAppearanceFadeInCurve.transform(
    elapsed.inMicroseconds / kMarkerAppearanceFadeDuration.inMicroseconds,
  );
}

/// A leaving marker's appearance opacity at [now]: 1 the instant [start] —
/// the tick it left the model — reaching 0 once
/// [kMarkerAppearanceFadeDuration] has elapsed, eased by
/// [kMarkerAppearanceFadeOutCurve] between.
double leaveAppearanceOpacity(Duration start, Duration now) {
  final elapsed = now - start;
  if (elapsed >= kMarkerAppearanceFadeDuration) return 0.0;
  if (elapsed <= Duration.zero) return 1.0;
  return 1.0 -
      kMarkerAppearanceFadeOutCurve.transform(
        elapsed.inMicroseconds / kMarkerAppearanceFadeDuration.inMicroseconds,
      );
}

/// One marker no longer present in the live model but still fading out —
/// retained with the ground position, screen position and content it held the
/// instant it left, since its old point indices no longer address anything in
/// a projections buffer now sized for the current model, and its content can
/// already have been dropped from the live map by the time this one finishes
/// fading. Exactly one of [image]/[body] is ever non-null, matching [entry]'s
/// own [MarkerForm].
class LeavingMarker {
  LeavingMarker({
    required this.entry,
    required this.cardAnchor,
    required this.seedAnchor,
    this.cardGround,
    this.seedGround,
    required this.image,
    required this.body,
    required this.start,
  });

  final MarkerEntry entry;
  final Offset? cardAnchor;
  final Offset? seedAnchor;

  /// The ground positions [cardAnchor] and [seedAnchor] were the projection
  /// of, retained so a fading marker can be reprojected rather than pinned —
  /// see [cardAnchorAt]. Null when the leave happened with no coherent buffer
  /// to read them out of.
  final ({double lat, double lng})? cardGround;
  final ({double lat, double lng})? seedGround;

  final ui.Image? image;
  final String? body;
  final Duration start;

  /// This marker's card anchor under [solver] — a sanctioned exception to
  /// the engine-projected pixel lock: a leaver has no indices left in the
  /// current positions buffer, so the only way it can track the ground is a
  /// Dart-side projection, and a sub-frame mispair on a card that is already
  /// fading out is imperceptible. Falls back to the frozen offset with no
  /// live camera (or no ground kept), and answers null when the live camera
  /// puts the anchor behind itself.
  Offset? cardAnchorAt(GroundToScreen? solver) =>
      _anchorAt(cardGround, cardAnchor, solver);

  /// [cardAnchorAt]'s ground-dot counterpart.
  Offset? seedAnchorAt(GroundToScreen? solver) =>
      _anchorAt(seedGround, seedAnchor, solver);

  static Offset? _anchorAt(
    ({double lat, double lng})? ground,
    Offset? frozen,
    GroundToScreen? solver,
  ) {
    if (ground == null || solver == null) return frozen;
    final point = solver.project(
      mercatorXFraction(ground.lng),
      mercatorYFraction(ground.lat),
    );
    return point == null ? null : Offset(point.sx, point.sy);
  }
}

/// One marker's resolved paint inputs for this tick — position, form and
/// its own fade-in/out progress — independent of whether it came from the
/// live model or a still-fading-out [LeavingMarker]. [childIndex] addresses
/// the Flow's children array, built in this same live-then-leaving order by
/// [MarkerOverlay].
class MarkerPaintEntry {
  const MarkerPaintEntry({
    required this.id,
    required this.postId,
    required this.form,
    required this.cardAnchor,
    required this.seedAnchor,
    required this.appearanceOpacity,
    required this.childIndex,
  });

  final String id;

  /// See [MarkerEntry.postId] — the post this marker's card previews.
  final String postId;

  final MarkerForm form;

  /// Raw (unculled) card-anchor screen offset — the projected centroid,
  /// before the float lift — or null when it never resolved this tick.
  final Offset? cardAnchor;

  /// Raw (unculled) ground-dot screen offset, or null when it never
  /// resolved this tick.
  final Offset? seedAnchor;

  /// This marker's join/leave fade alone — multiply by
  /// [priorityOpacityFor]'s result for the opacity actually painted.
  final double appearanceOpacity;

  final int childIndex;
}

/// This tick's marker paint order: [model]'s live entries plus [leaving]'s
/// retained ones, sorted by card-anchor screen-y ascending — lowest on
/// screen (nearest, under pitch) paints last, i.e. on top — with ties
/// (including an anchor that never resolved, sorted as if infinitely far)
/// broken by insertion order: live entries in [model] order, then leaving
/// entries in [leaving] order, so an overlapped pair never flaps frame to
/// frame. [focalId], when it matches an entry's id, forces that entry to
/// sort last regardless of its own y — restoring to plain y-order the
/// instant a different id (or null) is passed. The one ordering
/// [MarkerFlowDelegate] and [MarkerGroundPainter] both walk, so a card and
/// its own connector/dot can never fall out of depth agreement.
///
/// Live entries read [projections] and nothing else; [liveProjection] only
/// ever reaches [leaving], whose entries no longer have indices in it (see
/// [LeavingMarker.cardAnchorAt]).
List<MarkerPaintEntry> orderedPaintEntries(
  MarkerOverlayModel model,
  List<LeavingMarker> leaving,
  Float64List projections,
  Map<String, Duration> joinStarts,
  Duration now, {
  String? focalId,
  GroundToScreen? liveProjection,
}) {
  final items = <MarkerPaintEntry>[
    for (var i = 0; i < model.entries.length; i++)
      MarkerPaintEntry(
        id: model.entries[i].id,
        postId: model.entries[i].postId,
        form: model.entries[i].form,
        cardAnchor: _centroidOffset(model.entries[i], projections),
        seedAnchor: _rawSeedOffset(model.entries[i], projections),
        appearanceOpacity: joinAppearanceOpacity(
          joinStarts[model.entries[i].id],
          now,
        ),
        childIndex: i,
      ),
    for (var j = 0; j < leaving.length; j++)
      MarkerPaintEntry(
        id: leaving[j].entry.id,
        postId: leaving[j].entry.postId,
        form: leaving[j].entry.form,
        cardAnchor: leaving[j].cardAnchorAt(liveProjection),
        seedAnchor: leaving[j].seedAnchorAt(liveProjection),
        appearanceOpacity: leaveAppearanceOpacity(leaving[j].start, now),
        childIndex: model.entries.length + j,
      ),
  ];
  final order = List<int>.generate(items.length, (i) => i)
    ..sort((a, b) {
      final aFocal = focalId != null && items[a].id == focalId;
      final bFocal = focalId != null && items[b].id == focalId;
      if (aFocal != bFocal) return aFocal ? 1 : -1;
      final ya = items[a].cardAnchor?.dy ?? double.infinity;
      final yb = items[b].cardAnchor?.dy ?? double.infinity;
      final cmp = ya.compareTo(yb);
      return cmp != 0 ? cmp : a.compareTo(b);
    });
  return [for (final i in order) items[i]];
}

/// One card [MarkerFlowDelegate] actually painted this tick: the marker's
/// cluster id, the post its content previews ([MarkerEntry.postId]), the
/// screen rect it drew at, and its index in the tick's paint order — later
/// paints over earlier, so a tap resolves the highest index first.
typedef PaintedMarkerCard = ({
  String clusterId,
  String postId,
  Rect rect,
  int paintOrder,
});

/// The card rects the overlay last painted, the tap counterpart of the hull
/// push list: a finger tests the rectangles the eye saw, never a re-derived
/// shape. A card culled this tick, or held at zero opacity by its own
/// join/leave fade, is absent — invisible cards are untappable by
/// construction rather than by a check at tap time. Ground dots and
/// connectors are never recorded; only card frames are targets.
class MarkerCardRegistry {
  List<PaintedMarkerCard> _painted = const [];

  /// This tick's painted cards, in paint order.
  List<PaintedMarkerCard> get painted => _painted;

  /// Library-private so [MarkerFlowDelegate]'s paint pass is the only writer:
  /// nothing outside it knows what was drawn.
  void _publish(List<PaintedMarkerCard> cards) {
    _painted = cards;
  }

  /// Drops every rect — an overlay leaving the tree must stop answering for
  /// cards that are no longer on screen.
  void clear() {
    _painted = const [];
  }
}

/// [base] at [opacity] — the same [Color] instance back, unmodified, when
/// [opacity] is already 1.0 (the common steady-state case), so a fully
/// opaque frame costs no extra allocation.
Color _withOpacity(Color base, double opacity) =>
    opacity >= 1.0 ? base : base.withValues(alpha: base.a * opacity);

/// Paints one connector then one dot per [model] and [leaving] entry at
/// [projections]' current value, in [orderedPaintEntries]'s depth order —
/// the layer beneath the cards, one canvas pass for both. A connector is the
/// elbow [connectorRouteFor] routes between a marker's two anchors, drawn as
/// [elbowPathFor]'s stroked outline plus [pointerPathFor]'s filled triangle
/// at the card end. Each pair paints at that marker's own combined
/// appearance × priority opacity ([priorityOpacityFor]), so a dimmed or
/// fading card's line and dot track it exactly.
///
/// A dot's own visibility ([visibleDotOffsets]'s rule) is independent of its
/// connector's (gated on the card-anchor cull margin, and on the solver
/// finding a route at all): a marker whose card hasn't resolved, or whose
/// connector is culled or suppressed, still ties down to a dot.
class MarkerGroundPainter extends CustomPainter {
  MarkerGroundPainter({
    required this.model,
    required this.projections,
    this.leaving = const [],
    this.joinStarts = const {},
    this.now = _zeroNow,
    this.focalId,
    this.fadeBypass = false,
    this.liveCamera,
    this.liveSolverCache,
    Listenable? repaint,
  }) : super(repaint: repaint ?? projections);

  final MarkerOverlayModel model;
  final ValueListenable<Float64List?> projections;
  final List<LeavingMarker> leaving;
  final Map<String, Duration> joinStarts;

  /// See [MarkerOverlay.liveCamera] — the camera [leaving]'s markers are
  /// reprojected through while they fade.
  final LiveCameraReader? liveCamera;

  /// See [liveProjectionFor]'s `cache` — shared with [MarkerFlowDelegate] so
  /// the camera-move tick that changes it only refits once, not twice.
  final LiveSolverCache? liveSolverCache;

  /// See [orderedPaintEntries]'s `focalId` — the marker (if any) forced to
  /// paint last, on top of every other marker, this tick.
  final String? focalId;

  /// See [priorityOpacityFor]'s `bypass` — full opacity for every marker
  /// this tick, drill-open policy rather than a per-marker decision.
  final bool fadeBypass;

  /// This tick's clock reading for appearance-fade progress — a closure
  /// (rather than a plain [Duration]) because this same delegate instance
  /// keeps painting, unrebuilt, across every tick a fade animates through;
  /// reading through the closure is what makes each of those repaints see a
  /// fresh value. Defaults to a fixed zero for direct construction with no
  /// [leaving]/[joinStarts] to animate, where its value is never read.
  final Duration Function() now;

  @override
  void paint(Canvas canvas, Size size) {
    final points = projections.value;
    // A cleared buffer still leaves the fading markers to draw: they paint
    // from their own retained anchors, never from this one.
    if (points == null && leaving.isEmpty) return;
    final cardBounds = Rect.fromLTWH(
      -kMarkerCardCullMarginPx,
      -kMarkerCardCullMarginPx,
      size.width + 2 * kMarkerCardCullMarginPx,
      size.height + 2 * kMarkerCardCullMarginPx,
    );
    final dotBounds = Rect.fromLTWH(
      -kMarkerDotCullMarginPx,
      -kMarkerDotCullMarginPx,
      size.width + 2 * kMarkerDotCullMarginPx,
      size.height + 2 * kMarkerDotCullMarginPx,
    );
    final elbowPaint = Paint()
      ..strokeWidth = kMarkerStyle.connectorStrokeWidthPx
      ..style = PaintingStyle.stroke;
    final pointerPaint = Paint();
    final dotPaint = Paint();
    final order = orderedPaintEntries(
      model,
      leaving,
      points ?? _noProjections,
      joinStarts,
      now(),
      focalId: focalId,
      liveProjection: liveProjectionFor(liveCamera, size, liveSolverCache),
    );
    for (final item in order) {
      final opacity =
          item.appearanceOpacity *
          priorityOpacityFor(
            item.form,
            item.cardAnchor,
            size,
            bypass: fadeBypass,
          );
      final anchors = _connectorAnchorsFromRaw(
        item.cardAnchor,
        item.seedAnchor,
        cardBounds,
      );
      if (anchors != null) {
        final route = connectorRouteFor(
          item.form,
          anchors.cardScreen,
          anchors.groundScreen,
        );
        if (route != null) {
          elbowPaint.color = _withOpacity(kMarkerStyle.connectorColor, opacity);
          pointerPaint.color = _withOpacity(
            kMarkerStyle.connectorColor,
            opacity,
          );
          canvas.drawPath(elbowPathFor(route), elbowPaint);
          canvas.drawPath(pointerPathFor(route), pointerPaint);
        }
      }
      final seed = item.seedAnchor;
      if (seed != null && dotBounds.contains(seed)) {
        dotPaint.color = _withOpacity(kMapLayerStyle.groundDotColor, opacity);
        canvas.drawCircle(seed, kMapLayerStyle.groundDotRadiusPx, dotPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant MarkerGroundPainter oldDelegate) =>
      oldDelegate.model != model ||
      oldDelegate.projections != projections ||
      !identical(oldDelegate.leaving, leaving) ||
      !identical(oldDelegate.joinStarts, joinStarts) ||
      oldDelegate.focalId != focalId ||
      oldDelegate.fadeBypass != fadeBypass;
}

/// Positions each [model] and [leaving] entry's card child horizontally
/// centred above its centroid anchor, lifted by [kMarkerCardFloatPx], in
/// [orderedPaintEntries]'s depth order (lowest on screen paints last, i.e.
/// on top). Each card paints at its own combined appearance × priority
/// opacity ([priorityOpacityFor]) — position, depth, fade all resolve in one
/// paint pass, zero rebuilds, zero relayouts.
///
/// [projections] is this delegate's `repaint` listenable: a new engine tick
/// repaints without relaying out or rebuilding the widget that owns it.
/// Layout only needs redoing when [model] itself changes (a fresh
/// content-cadence build), since only then can a child's own natural size
/// have changed.
class MarkerFlowDelegate extends FlowDelegate {
  MarkerFlowDelegate({
    required this.model,
    required this.projections,
    this.leaving = const [],
    this.joinStarts = const {},
    this.now = _zeroNow,
    this.focalId,
    this.fadeBypass = false,
    this.liveCamera,
    this.liveSolverCache,
    this.cardRegistry,
    Listenable? repaint,
  }) : super(repaint: repaint ?? projections);

  final MarkerOverlayModel model;
  final ValueListenable<Float64List?> projections;
  final List<LeavingMarker> leaving;
  final Map<String, Duration> joinStarts;

  /// See [MarkerGroundPainter.liveCamera] — the same reader, shared so a
  /// fading card and its own connector/dot are projected identically.
  final LiveCameraReader? liveCamera;

  /// See [MarkerGroundPainter.liveSolverCache].
  final LiveSolverCache? liveSolverCache;

  /// Where each tick's painted card rects are published for tap resolution.
  /// Optional: a delegate with no registry paints but is not a tap authority.
  final MarkerCardRegistry? cardRegistry;

  /// See [MarkerGroundPainter.focalId].
  final String? focalId;

  /// See [MarkerGroundPainter.fadeBypass].
  final bool fadeBypass;

  /// See [MarkerGroundPainter.now] — the same live clock reading, shared so
  /// the two paint paths never disagree on a marker's appearance progress.
  final Duration Function() now;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      const BoxConstraints();

  @override
  void paintChildren(FlowPaintingContext context) {
    final cards = <PaintedMarkerCard>[];
    // Measurement only: the same rects, plus the form and leaving flag the
    // published list has no reason to carry. Null (and every `?.add` below a
    // no-op) outside a debug build.
    final probed = reloadProbe.enabled ? <PaintedCardSample>[] : null;
    var painted = 0;
    final points = projections.value;
    // See [MarkerGroundPainter.paint] — a cleared buffer still leaves the
    // fading cards to draw, and only a pass with neither is nothing to do.
    if (points == null && leaving.isEmpty) {
      cardRegistry?._publish(cards);
      return;
    }
    final bounds = Rect.fromLTWH(
      -kMarkerCardCullMarginPx,
      -kMarkerCardCullMarginPx,
      context.size.width + 2 * kMarkerCardCullMarginPx,
      context.size.height + 2 * kMarkerCardCullMarginPx,
    );
    final liveProjection = liveProjectionFor(
      liveCamera,
      context.size,
      liveSolverCache,
    );
    if (points != null &&
        liveProjection != null &&
        markerProfiler.parityDue()) {
      markerProfiler.recordParity(worstParityPx(model, points, liveProjection));
    }
    final order = orderedPaintEntries(
      model,
      leaving,
      points ?? _noProjections,
      joinStarts,
      now(),
      focalId: focalId,
      liveProjection: liveProjection,
    );
    for (final item in order) {
      final anchor = item.cardAnchor;
      if (anchor == null || !bounds.contains(anchor)) continue;
      final size = context.getChildSize(item.childIndex);
      if (size == null) continue;
      final opacity =
          item.appearanceOpacity *
          priorityOpacityFor(
            item.form,
            anchor,
            context.size,
            bypass: fadeBypass,
          );
      // A fully transparent card is skipped rather than painted invisibly:
      // the same pixels either way, and it keeps the published set and the
      // drawn set one and the same list.
      if (opacity <= 0) continue;
      final rect = Rect.fromLTWH(
        anchor.dx - size.width / 2,
        anchor.dy - size.height - kMarkerCardFloatPx,
        size.width,
        size.height,
      );
      context.paintChild(
        item.childIndex,
        transform: Matrix4.translationValues(rect.left, rect.top, 0),
        opacity: opacity,
      );
      painted++;
      cards.add((
        clusterId: item.id,
        postId: item.postId,
        rect: rect,
        paintOrder: cards.length,
      ));
      probed?.add((
        clusterId: item.id,
        postId: item.postId,
        isText: item.form is TextMarker,
        rect: rect,
        // Everything past the live model's own entries is a LeavingMarker,
        // positioned by this overlay's own projection rather than by the
        // engine's.
        leaving: item.childIndex >= model.entries.length,
      ));
    }
    // Every painted child is published and nothing else is — the invariant a
    // tap target depends on, since anything published without a matching
    // paintChild would answer for pixels that never landed.
    assert(cards.length == painted);
    cardRegistry?._publish(cards);
    if (probed != null) reloadProbe.recordPaintedCards(probed);
  }

  @override
  bool shouldRepaint(covariant MarkerFlowDelegate oldDelegate) =>
      oldDelegate.model != model ||
      oldDelegate.projections != projections ||
      !identical(oldDelegate.leaving, leaving) ||
      !identical(oldDelegate.joinStarts, joinStarts) ||
      oldDelegate.focalId != focalId ||
      oldDelegate.fadeBypass != fadeBypass ||
      !identical(oldDelegate.cardRegistry, cardRegistry);

  @override
  bool shouldRelayout(covariant MarkerFlowDelegate oldDelegate) =>
      oldDelegate.model != model || !identical(oldDelegate.leaving, leaving);
}

/// Ground-dot/connector and card layers mounted above `MapPatina`, inside an
/// `IgnorePointer` so taps stay with the map beneath it. Fills whatever
/// space its parent gives it — mount it as a `MapPatina` sibling in the same
/// `Stack` so both share one coordinate space and a dot, line or card lands
/// exactly on its engine-projected pixel. Dots and connectors paint
/// underneath cards, all off the same [projections] tick, depth-sorted and
/// priority-faded together; a joining or leaving entry eases in or out on
/// its own timer instead, independent of whether the map itself is moving.
/// Mounted above `MapPatina` with [projections] fed straight from
/// [MapPatinaState.projections] (see that field's doc) — a
/// [MarkerProjection]'s `source` is the identity token proving its
/// `positions` were actually computed from this overlay's own
/// [MarkerOverlayModel.points], never a value to trust by convention. See
/// [_MarkerOverlayState._onProjectionsChanged] for how a still-catching-up
/// publish (source not yet matching a just-arrived [model]) is handled: held
/// rather than mispainted or blanked.
class MarkerOverlay extends StatefulWidget {
  const MarkerOverlay({
    super.key,
    required this.model,
    required this.projections,
    this.focalMarkerId,
    this.bypassPriorityFade = false,
    this.liveCamera,
    this.cardRegistry,
  });

  final MarkerOverlayModel model;
  final ValueListenable<MarkerProjection?> projections;

  /// Where a marker that is fading out reads the camera from, since it no
  /// longer has indices in [projections] — see [LeavingMarker.cardAnchorAt].
  /// Null (the default) leaves every leaver at the offsets it froze.
  final LiveCameraReader? liveCamera;

  /// Where this overlay publishes the card rects it paints, for the map's
  /// single tap resolver to test against — see [MarkerCardRegistry]. Cleared
  /// when this overlay leaves the tree, so a hidden overlay answers no taps.
  final MarkerCardRegistry? cardRegistry;

  /// The marker id (a cluster's seed id) that paints above every other
  /// marker this build — see [orderedPaintEntries]'s `focalId`. Null is
  /// plain y-order.
  final String? focalMarkerId;

  /// Bypasses the priority fade for every marker this build — see
  /// [priorityOpacityFor]'s `bypass`.
  final bool bypassPriorityFade;

  @override
  State<MarkerOverlay> createState() => _MarkerOverlayState();
}

class _MarkerOverlayState extends State<MarkerOverlay>
    with SingleTickerProviderStateMixin {
  final Map<String, Duration> _joinStarts = {};
  final List<LeavingMarker> _leaving = [];

  /// One cache for both painters this state builds -- see
  /// [MarkerGroundPainter.liveSolverCache]'s doc on why sharing it means a
  /// camera-move tick refits the live solver once, not twice.
  final _liveSolverCache = LiveSolverCache();

  /// The fade clock: [_MarkerOverlayState]'s own notion of "now", advanced
  /// only by [_fadeTicker]'s callback -- never [DateTime.now()] (real time
  /// does not track a paused/fast-forwarded engine, or a test's fake clock)
  /// and never a raw frame timestamp (unavailable outside an active frame,
  /// which the [paint] re-invocation behind widget-test matchers is not).
  /// Doubles as the repaint trigger merged into both painters' `repaint`
  /// listenable, so setting it is what turns an elapsed tick into a
  /// repainted frame.
  final ValueNotifier<Duration> _clock = ValueNotifier<Duration>(Duration.zero);

  /// Created exactly once, in [initState] -- [SingleTickerProviderStateMixin]
  /// permits exactly one [createTicker] call for this State's entire
  /// lifetime, so every later fade session reuses this same [Ticker] via
  /// [Ticker.start]/[Ticker.stop] rather than creating a fresh one. A second
  /// `createTicker` call throws, so nothing here may call it again.
  late final Ticker _fadeTicker;

  /// The model actually painted -- lags [MarkerOverlay.model] until
  /// [_onProjectionsChanged] sees a publish whose token matches the new
  /// model's own points list. [_reconcile] (and so the Flow's own children,
  /// built off this rather than [widget.model] in [build]) only ever steps
  /// forward across one of these confirmed transitions, never a bare
  /// [widget.model] change, so a live entry list and its positions buffer
  /// can never be paired across two different models.
  late MarkerOverlayModel _paintedModel;

  /// The positions paired with [_paintedModel] -- the [MarkerProjection.positions]
  /// from the last publish whose `source` matched [_paintedModel.points].
  /// Read live by the painters (this is their `projections`), so a
  /// same-model refresh updates it without a rebuild; null before the first
  /// coherent publish ever lands.
  final ValueNotifier<Float64List?> _paintedPositions =
      ValueNotifier<Float64List?>(null);

  /// [_clock]'s value at the moment the current [_fadeTicker] session
  /// started -- [Ticker] measures its own `elapsed` from its own `start()`,
  /// so this is what lets a later session's ticks keep landing on the same
  /// clock a still-fading entry from an earlier, since-stopped session
  /// recorded its [LeavingMarker.start]/[_joinStarts] entry against.
  Duration _tickerBase = Duration.zero;

  @override
  void initState() {
    super.initState();
    _paintedModel = widget.model;
    _fadeTicker = createTicker(_onFadeTick);
    widget.projections.addListener(_onProjectionsChanged);
    _onProjectionsChanged();
  }

  @override
  void didUpdateWidget(covariant MarkerOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.projections, widget.projections)) {
      oldWidget.projections.removeListener(_onProjectionsChanged);
      widget.projections.addListener(_onProjectionsChanged);
    }
    // Re-checks coherence against whatever [widget.projections] already
    // holds, in case the model that just arrived is already the one the
    // last publish matched (e.g. iOS's synchronous same-tick pairing, or a
    // test driving `projections` ahead of the model swap).
    _onProjectionsChanged();
  }

  /// Adopts [MarkerOverlay.projections]'s current value into [_paintedModel]/
  /// [_paintedPositions] when its `source` is identical to [widget.model]'s
  /// own points list -- the hold: a token mismatch is a no-op, leaving
  /// whatever was last painted on screen rather than pairing fresh entries
  /// against another model's positions, or blanking. A same-[_paintedModel]
  /// match just refreshes the position buffer (no rebuild — the painters
  /// read it live); a model catch-up additionally runs [_reconcile] and
  /// rebuilds, since the Flow's own child list depends on [_paintedModel].
  ///
  /// A null publish is read against the marker list in hand rather than taken
  /// at face value: with an empty list it is the engine saying "place
  /// nothing", which is content and takes [_clearPainted]; with a non-empty
  /// one it is a publish the engine could not pair (an empty delay slot, a
  /// just-recreated engine), and holds like any other unpairable one.
  void _onProjectionsChanged() {
    final proj = widget.projections.value;
    if (proj == null) {
      reloadProbe.recordNullPublish();
      // "Place nothing" only when there is nothing to place. With a marker
      // list still in hand, a null is the delay buffer having nothing from
      // last tick to pair with (frame-sync-research.md's parity route) or an
      // engine that has just been recreated -- an unusable publish, not a
      // content message, and held exactly as an unpairable one is.
      if (widget.model.points.isEmpty) _clearPainted();
      return;
    }

    if (identical(proj.source, widget.model.points)) {
      settleProfiler.recordProjectionPairing(ProjectionPairing.stepped);
      reloadProbe.recordPairing(ProjectionPairing.stepped);
      markerProfiler.recordPairing(tracked: true, dropped: false);
      reloadProbe.recordModelPaired(widget.model.points);
      if (identical(_paintedModel, widget.model)) {
        _paintedPositions.value = proj.positions;
        return;
      }
      final oldModel = _paintedModel;
      final oldPositions = _paintedPositions.value;
      setState(() => _paintedModel = widget.model);
      _paintedPositions.value = proj.positions;
      _reconcile(oldModel, oldPositions);
      return;
    }

    // Computed from the model still on screen, not the one just handed down:
    // coherent with what is painted, so it keeps those markers tracking the
    // camera while the newer model waits for its own publish. Dropping it
    // instead freezes them for a whole tick -- one Android always spends,
    // since a publish there carries the previous tick's slot.
    if (identical(proj.source, _paintedModel.points)) {
      settleProfiler.recordProjectionPairing(ProjectionPairing.tracked);
      reloadProbe.recordPairing(ProjectionPairing.tracked);
      markerProfiler.recordPairing(tracked: true, dropped: false);
      _paintedPositions.value = proj.positions;
    } else {
      settleProfiler.recordProjectionPairing(ProjectionPairing.dropped);
      reloadProbe.recordPairing(ProjectionPairing.dropped);
      markerProfiler.recordPairing(tracked: false, dropped: true);
    }
  }

  /// Steps the painted model to empty for a null publish — the engine saying
  /// it placed nothing this tick. Every live entry moves into [_leaving] and
  /// runs the ordinary leave fade, tracking the ground as it goes, instead of
  /// staying pinned to the pixels it last had while the camera moves under
  /// it. Idempotent, because a marker-less engine republishes null every
  /// tick: the guard is [_paintedPositions] rather than the model, since
  /// nothing is on screen until a publish has paired at least once — which is
  /// also what keeps the [initState] call out of `setState`.
  void _clearPainted() {
    if (_paintedPositions.value == null) return;
    final oldModel = _paintedModel;
    final oldPositions = _paintedPositions.value;
    setState(() => _paintedModel = MarkerOverlayModel.empty);
    _paintedPositions.value = null;
    _reconcile(oldModel, oldPositions);
  }

  /// Diffs [oldModel] against the just-caught-up [_paintedModel] by id: a
  /// newly present id starts a fade-in; a newly absent one moves into
  /// [_leaving], retaining the screen position and bitmap it held at
  /// [oldPositions] -- the buffer that was still coherent with [oldModel] the
  /// instant before this catch-up, never a newer (mismatched-index) one. An
  /// id that rejoins before its leave finished drops back out of [_leaving]
  /// rather than fading in on top of itself. The very first model (mount, no
  /// prior paint to diff against) never reaches here, so nothing fades in on
  /// initial load.
  void _reconcile(MarkerOverlayModel oldModel, Float64List? oldPositions) {
    // Timed as one block: a drill landing retires its whole outgoing marker
    // set here in one call, and this is the one site that builds a
    // LeavingMarker (and so retains its bitmap) per departing entry.
    final stopwatch = markerProfiler.running ? (Stopwatch()..start()) : null;
    final now = _clock.value;
    final oldIds = {for (final e in oldModel.entries) e.id};
    final newIds = {for (final e in _paintedModel.entries) e.id};

    for (final entry in _paintedModel.entries) {
      if (!oldIds.contains(entry.id)) _joinStarts[entry.id] = now;
    }
    if (reloadProbe.enabled) {
      reloadProbe.recordRejoinsWhileFading(
        _leaving.where((l) => newIds.contains(l.entry.id)).length,
      );
    }
    _leaving.removeWhere((l) => newIds.contains(l.entry.id));
    for (final entry in oldModel.entries) {
      if (newIds.contains(entry.id)) continue;
      // Taken from the model's own lng/lat list, not the projections buffer:
      // this is what the frozen offsets below were computed from, and the
      // only thing left that a live camera can reproject.
      final cardGround = _groundAt(oldModel.points, entry.centroidIdx);
      if (cardGround == null) markerProfiler.recordNullGroundLeaver(entry.id);
      _leaving.add(
        LeavingMarker(
          entry: entry,
          cardAnchor: oldPositions == null
              ? null
              : _centroidOffset(entry, oldPositions),
          seedAnchor: oldPositions == null
              ? null
              : _rawSeedOffset(entry, oldPositions),
          cardGround: cardGround,
          seedGround: _groundAt(oldModel.points, entry.seedIdx),
          image: oldModel.photoImages[entry.id],
          body: oldModel.cardBodies[entry.id],
          start: now,
        ),
      );
    }
    markerProfiler.recordLeavers(_leaving.length);
    _ensureFadeTicker();
    if (stopwatch != null) {
      markerProfiler.recordSpan(
        SpanName.overlayReconcile,
        stopwatch.elapsedMicroseconds / 1000,
      );
    }
  }

  /// Starts [_fadeTicker] (idempotent -- a no-op while it's already
  /// [Ticker.isActive]) whenever a fresh join or leave needs animating.
  /// Never calls [createTicker] itself: that single call already happened
  /// once, in [initState].
  void _ensureFadeTicker() {
    if (_fadeTicker.isActive) return;
    if (_joinStarts.isEmpty && _leaving.isEmpty) return;
    _tickerBase = _clock.value;
    _fadeTicker.start();
  }

  /// Runs only while [_joinStarts] or [_leaving] is non-empty (started by
  /// [_ensureFadeTicker], stopped here -- never disposed here, since
  /// [_fadeTicker] is reused across every later fade session) — ticking
  /// forever for markers that are not animating would cost a repaint every
  /// frame for nothing. A settled join is pruned silently (its opacity
  /// already reads 1.0 whether tracked or not); a settled leave is dropped
  /// via [setState] since removing it changes the Flow's own child count.
  void _onFadeTick(Duration elapsed) {
    final now = _tickerBase + elapsed;
    _joinStarts.removeWhere(
      (_, start) => now - start >= kMarkerAppearanceFadeDuration,
    );
    final settled = _leaving
        .where((l) => now - l.start >= kMarkerAppearanceFadeDuration)
        .toSet();
    _clock.value = now;
    if (settled.isNotEmpty) {
      setState(() => _leaving.removeWhere(settled.contains));
      markerProfiler.recordLeavers(_leaving.length);
    }
    if (_joinStarts.isEmpty && _leaving.isEmpty) {
      _fadeTicker.stop();
    }
  }

  @override
  void dispose() {
    widget.cardRegistry?.clear();
    widget.projections.removeListener(_onProjectionsChanged);
    if (_fadeTicker.isActive) _fadeTicker.stop();
    _fadeTicker.dispose();
    _clock.dispose();
    _paintedPositions.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final model = _paintedModel;
    final leaving = List<LeavingMarker>.unmodifiable(_leaving);
    final joinStarts = Map<String, Duration>.unmodifiable(_joinStarts);
    final repaint = Listenable.merge([_paintedPositions, _clock]);
    Duration now() => _clock.value;
    return Stack(
      children: [
        CustomPaint(
          size: Size.infinite,
          painter: MarkerGroundPainter(
            model: model,
            projections: _paintedPositions,
            leaving: leaving,
            joinStarts: joinStarts,
            now: now,
            focalId: widget.focalMarkerId,
            fadeBypass: widget.bypassPriorityFade,
            liveCamera: widget.liveCamera,
            liveSolverCache: _liveSolverCache,
            repaint: repaint,
          ),
        ),
        // .unwrapped: each child is already its own RepaintBoundary below,
        // keyed per marker id so a card's raster survives a reorder in
        // `model.entries` -- the default constructor's automatic (unkeyed)
        // wrapping would defeat that, doubling the boundary and losing the
        // key. No clip: nothing here needs to hard-edge against the layer's
        // own bounds, and clipping would show up as a paint operation on an
        // otherwise empty frame (no projections yet, or every card culled).
        Flow.unwrapped(
          delegate: MarkerFlowDelegate(
            model: model,
            projections: _paintedPositions,
            leaving: leaving,
            joinStarts: joinStarts,
            now: now,
            focalId: widget.focalMarkerId,
            fadeBypass: widget.bypassPriorityFade,
            liveCamera: widget.liveCamera,
            liveSolverCache: _liveSolverCache,
            cardRegistry: widget.cardRegistry,
            repaint: repaint,
          ),
          clipBehavior: Clip.none,
          children: [
            for (final entry in model.entries)
              RepaintBoundary(
                key: ValueKey(entry.id),
                child: MarkerCard(
                  id: entry.id,
                  form: entry.form,
                  photoImages: model.photoImages,
                  cardBodies: model.cardBodies,
                ),
              ),
            for (final l in leaving)
              RepaintBoundary(
                key: ValueKey(('leaving', l.entry.id)),
                child: MarkerCard.retained(
                  id: l.entry.id,
                  form: l.entry.form,
                  image: l.image,
                  body: l.body,
                ),
              ),
          ],
        ),
      ],
    );
  }
}
