/// The scripted movement table the marker-load profiling run plays, and the
/// runner that drives it through the engine's own eased camera writes and
/// programmatic flings — never synthesized touches, so a movement is the same
/// motion on every device.
///
/// Every section starts from one baseline pose, so a section behaves
/// identically wherever it lands in the run order; what does differ by order
/// is cache warmth, which the run's own `media_cache`/`bin_cache` events make
/// visible rather than confusing.
///
/// Carries no test of its own — `flutter test` collects `*_test.dart` only,
/// so this is a library `marker_profile_test.dart` imports.
library;

import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/mercator.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/features/map/cluster_bin_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart'
    show kNearRadius;
import 'package:geo_social/features/map/ui/map_screen/test_hooks.dart';

import './scheduling_probe.dart' show londonLat, londonLng;

// ── Baseline ──────────────────────────────────────────────────────────────

/// The pose every section is reset to before it runs.
const double kBaselineZoom = 18.0;
const double kBaselinePitch = 0.0;
const double kBaselineBearing = 0.0;
const double kBaselineLat = londonLat;
const double kBaselineLng = londonLng;

/// Ease the baseline reset itself takes. Never scaled by the speed
/// multiplier: it is setup, not one of the movements being compared.
const Duration kBaselineEase = Duration(milliseconds: 600);

/// Quiet time after every move, so what a move started has frames to land in
/// before the next one begins. Scaled by the speed multiplier like any other
/// duration. Tunable.
const Duration kSettlePause = Duration(seconds: 1);

/// Quiet time between two camera-write legs that chain inside *one* move's
/// body — a move boundary (and so [kSettlePause]) never falls between them,
/// so without this a rotation's internal quarter-turn steps, or a move's own
/// out-then-back legs, would otherwise run back to back with no frames for a
/// reselect or a marker fade-in to land in between. Long enough for both
/// (the fade is [kMarkerAppearanceFadeDuration], comfortably under this);
/// short enough not to bloat a run built from many such legs. Scaled by the
/// speed multiplier the same way [kSettlePause] is — the frames it produces
/// are loose frames inside the open move, exactly like settle-pause frames
/// are loose frames between moves. Tunable.
const Duration kInterLegRest = Duration(milliseconds: 500);

/// Time a fling is given to decay before its move closes — flings have no
/// scripted duration of their own. Tunable.
const Duration kFlingWindow = Duration(milliseconds: 2500);

/// Time a drill move is held open past the cluster subdivision landing, so
/// the camera flight the drill kicks off is attributed to the drill rather
/// than to the quiet pause after it. Tunable.
const Duration kDrillFlightWindow = Duration(milliseconds: 1500);

// ── Run parameters ────────────────────────────────────────────────────────

/// Divides every scripted duration in a run, so the same movements can be
/// played at human speed and at bot speed and read side by side. 2.0 runs
/// everything twice as fast. Set with `--dart-define=SPEED=…`; parsed from a
/// string because only int/bool/String have a `fromEnvironment`.
const String _kSpeedDefine = String.fromEnvironment('SPEED', defaultValue: '1');
final double kSpeedMultiplier = double.tryParse(_kSpeedDefine) ?? 1.0;

/// Ordered movement selection: section names separated by commas, or `all`
/// for the standard order minus the static hold. Set with
/// `--dart-define=MOVES=…`.
const String kMovesSelection = String.fromEnvironment(
  'MOVES',
  defaultValue: 'all',
);

/// Every section, in the standard order `all` expands to. The static hold is
/// deliberately last and excluded from `all` — it is a rest-state sanity
/// check, not part of a movement comparison.
const List<String> kAllSections = [
  'pan_zoom',
  'excursion',
  'rotations',
  'pitch_tiers',
  'fling',
  'drills',
  'parallel_drills',
  'compound',
];

/// [kMovesSelection] resolved to the section names actually run, in order.
/// Unknown names are dropped rather than failing the run, so a typo costs one
/// section instead of a whole device pass.
List<String> selectedSections([String selection = kMovesSelection]) {
  final names = selection.trim() == 'all'
      ? kAllSections
      : selection.split(',').map((name) => name.trim());
  return [
    for (final name in names)
      if (sectionRunners.containsKey(name)) name,
  ];
}

/// [duration] under the run's speed multiplier.
Duration scaled(Duration duration) => Duration(
  microseconds: (duration.inMicroseconds / kSpeedMultiplier).round(),
);

// ── Geometry derived from the tunables ────────────────────────────────────

/// The zoom sitting at the geometric centre of the cluster bin [steps]
/// coarser than the one [fromZoom] falls in at [latDeg]. Derived from the
/// generated boundary table rather than an offset guessed against it, so a
/// retune of the bin tunables moves these movements with it — and the centre
/// of a bin is the one zoom the bin's own hysteresis can never argue with.
double zoomForBinStepsOut(double fromZoom, int steps, {double? latDeg}) {
  final lat = latDeg ?? kBaselineLat;
  final from = effectiveDistanceMetres(
    zoom: fromZoom,
    latDeg: lat,
    viewportRatio: 1.0,
  );
  final bin = binForDistance(from, previousBin: null);
  final index = bin - steps - (kMinZoomBin + 1);
  final sqrtRatio = sqrt(kClusterBinRatio);
  // The coarsest bin has no upper boundary to take a midpoint of, so its
  // representative distance extrapolates one step past the table's first.
  final target = index < 0
      ? kClusterBinBoundariesMetres.first * sqrtRatio
      : kClusterBinBoundariesMetres[min(
              index,
              kClusterBinBoundariesMetres.length - 1,
            )] /
            sqrtRatio;
  // Effective distance halves per zoom level, so the ratio between two
  // distances is a plain log2 in zoom.
  return (fromZoom - log(target / from) / ln2).clamp(kMinZoom, kMaxZoom);
}

/// The zoom whose [effectiveDistanceMetres] sits at [bin]'s own
/// geometric-midpoint representative distance — the zoom the bin's own
/// hysteresis band is centred on. Reuses [zoomForBinStepsOut]'s bin-relative
/// maths by first finding how many bin steps [fromZoom] itself sits from
/// [bin], so a retune of the bin table moves this zoom with it exactly as it
/// does the sweep's own tiers.
double zoomForBin(int bin, {double fromZoom = kBaselineZoom, double? latDeg}) {
  final lat = latDeg ?? kBaselineLat;
  final at = effectiveDistanceMetres(
    zoom: fromZoom,
    latDeg: lat,
    viewportRatio: 1.0,
  );
  final fromBin = binForDistance(at, previousBin: null);
  return zoomForBinStepsOut(fromZoom, fromBin - bin, latDeg: lat);
}

/// The effective-distance boundary between [bin] and its next-coarser
/// neighbour (`bin - 1`) — the same edge [binForDistance] tests a camera
/// pulling back out of [bin] against.
double binOuterBoundaryMetres(int bin) =>
    kClusterBinBoundariesMetres[bin - (kMinZoomBin + 1)];

/// The zoom whose [effectiveDistanceMetres] equals [targetMetres], anchored
/// off [fromZoom]'s own effective distance — effective distance halves per
/// +1 zoom, so converting a target distance to a zoom is a plain log2 ratio.
/// The same tail maths [zoomForBinStepsOut] runs off a boundary-table lookup,
/// generalised here to an arbitrary target distance.
double zoomForEffectiveDistance(
  double targetMetres, {
  double fromZoom = kBaselineZoom,
  double? latDeg,
}) {
  final lat = latDeg ?? kBaselineLat;
  final from = effectiveDistanceMetres(
    zoom: fromZoom,
    latDeg: lat,
    viewportRatio: 1.0,
  );
  return (fromZoom - log(targetMetres / from) / ln2).clamp(kMinZoom, kMaxZoom);
}

/// Ground radius the harness's dataset sits within, around [kBaselineLat]/
/// [kBaselineLng] — the same server-enforced readable disc every post is
/// bounded by ([kNearRadius]), since that disc is exactly what bounds the
/// seeded dataset itself. Named under the harness's own vocabulary rather
/// than spelling out the fetch-provider's import at every call site.
const double kDataRadiusMetres = kNearRadius;

/// Safety fraction taken off [kDataRadiusMetres] before sizing any move's
/// travel budget. Covers two things: the path's own curvature (mercator
/// isn't flat over hundreds of metres) and the fact that
/// [viewportHalfDiagonalMetres] is a flat, pitch-0 estimate — pitch can only
/// grow a viewport's true footprint past it, never shrink it, so this margin
/// keeps a pitched move's travel budget a floor rather than a claimed exact
/// bound.
const double kCoverageSafetyFraction = 0.9;

/// Ground half-extent in metres covering [pixelSpan] logical pixels at
/// [zoom]/[latDeg] — the flat projection [metresPerPixel] gives directly.
double viewportHalfExtentMetres({
  required double zoom,
  required double pixelSpan,
  required double latDeg,
}) => metresPerPixel(zoom, latDeg) * pixelSpan / 2;

/// The flat-viewport half-diagonal at [zoom]/[latDeg] for a [viewport] of
/// screen pixels — the farthest a viewport's own corner sits from its own
/// centre, so subtracting it from [kDataRadiusMetres] bounds a move's travel
/// to keep the *whole* viewport inside the dataset disc, not merely its
/// centre point.
double viewportHalfDiagonalMetres({
  required double zoom,
  required Size viewport,
  required double latDeg,
}) {
  final halfW = viewportHalfExtentMetres(
    zoom: zoom,
    pixelSpan: viewport.width,
    latDeg: latDeg,
  );
  final halfH = viewportHalfExtentMetres(
    zoom: zoom,
    pixelSpan: viewport.height,
    latDeg: latDeg,
  );
  return sqrt(halfW * halfW + halfH * halfH);
}

/// Largest distance from the dataset centre a move can travel to at [zoom]
/// while keeping the whole [viewport] inside [kDataRadiusMetres] of it,
/// under [kCoverageSafetyFraction]'s margin. A pan sized against this bound
/// — or a loop whose farthest point respects it — never runs the camera onto
/// empty ground: the whole screen stays over the dataset for as long as the
/// move stays inside the bound.
double safeTravelRadiusMetres({
  required double zoom,
  required Size viewport,
  required double latDeg,
}) =>
    kCoverageSafetyFraction * kDataRadiusMetres -
    viewportHalfDiagonalMetres(zoom: zoom, viewport: viewport, latDeg: latDeg);

/// [metres] from `lat`/`lng` along a compass [headingDeg] (0 north, 90 east),
/// as a new lat/lng. Mercator is conformal, so one isotropic fraction radius
/// serves both axes.
({double lat, double lng}) groundOffset({
  required double lat,
  required double lng,
  required double metres,
  required double headingDeg,
}) {
  final fraction = mercatorRadiusFraction(metres, lat);
  final heading = headingDeg * pi / 180;
  final mx = mercatorXFraction(lng) + fraction * sin(heading);
  final my = (mercatorYFraction(lat) - fraction * cos(heading)).clamp(0.0, 1.0);
  return (
    lat: latDegFromMercatorYFraction(my),
    lng: lngDegFromMercatorXFraction(mx),
  );
}

// ── Runner ────────────────────────────────────────────────────────────────

/// Drives one section's moves and emits its records. Holds the pose it has
/// written rather than reading the engine back per step, so a move's logged
/// params describe what was asked for even mid-ease; a fling, whose landing
/// pose nothing scripted, re-syncs from the engine afterwards.
class MoveRunner {
  MoveRunner({
    required this.tester,
    required this.hooks,
    required this.container,
    required this.viewport,
  });

  final WidgetTester tester;
  final MapScreenTestHooks hooks;
  final ProviderContainer container;

  /// The map surface's own size — the anchor fling velocities are expressed
  /// against, so a fling covers the same fraction of the view on any device.
  final Size viewport;

  double _lat = kBaselineLat;
  double _lng = kBaselineLng;
  double _zoom = kBaselineZoom;
  double _bearing = kBaselineBearing;
  double _pitch = kBaselinePitch;

  int _section = -1;

  /// Runs [body] in real time and lets the tree catch up afterwards — every
  /// wait in a driven move goes through here, so the engine's own ease is
  /// what advances the camera rather than a pumped clock.
  Future<void> _real(Future<void> Function() body) async {
    await tester.runAsync(body);
    await tester.pump();
  }

  Future<void> _wait(Duration duration) =>
      _real(() => Future<void>.delayed(duration));

  /// Returns the camera to the baseline pose. Outside any move, so its own
  /// frames read as the setup they are.
  Future<void> baselineReset() async {
    _lat = kBaselineLat;
    _lng = kBaselineLng;
    _zoom = kBaselineZoom;
    _bearing = kBaselineBearing;
    _pitch = kBaselinePitch;
    await _real(() async {
      hooks.setCamera(
        lat: _lat,
        lng: _lng,
        zoom: _zoom,
        bearing: _bearing,
        pitch: _pitch,
        ease: kBaselineEase,
      );
      await Future<void>.delayed(kBaselineEase + kSettlePause);
    });
  }

  /// Opens a section, runs [body], closes it.
  Future<void> section(String name, Future<void> Function() body) async {
    _section = markerProfiler.sectionStart(name);
    await body();
    markerProfiler.sectionEnd(_section);
  }

  /// One move: its records around [body], then the settle pause. Frames in
  /// that pause fall outside any move by design — the format groups
  /// positionally, and quiet time is not part of the movement.
  Future<void> move(
    String desc,
    Map<String, Object?> params,
    Future<void> Function() body,
  ) async {
    final id = markerProfiler.moveStart(
      section: _section,
      desc: desc,
      params: {...params, 'bin': container.read(clusterBinProvider)},
    );
    await body();
    markerProfiler.moveEnd(id);
    await _wait(scaled(kSettlePause));
  }

  /// [kInterLegRest], for a move body chaining two camera-write legs with no
  /// move boundary — and so no [kSettlePause] — between them.
  Future<void> rest() => _wait(scaled(kInterLegRest));

  /// One eased camera write, awaited for exactly its own scaled duration —
  /// the engine lands the ease over the same window.
  Future<void> ease({
    double? lat,
    double? lng,
    double? zoom,
    double? bearing,
    double? pitch,
    required Duration duration,
  }) async {
    _lat = lat ?? _lat;
    _lng = lng ?? _lng;
    _zoom = zoom ?? _zoom;
    _bearing = bearing ?? _bearing;
    _pitch = pitch ?? _pitch;
    final span = scaled(duration);
    await _real(() async {
      hooks.setCamera(
        lat: lat,
        lng: lng,
        zoom: zoom,
        bearing: bearing,
        pitch: pitch,
        ease: span,
      );
      await Future<void>.delayed(span);
    });
  }

  /// A pan of [metres] along [headingDeg], eased over [duration].
  Future<void> pan({
    required double metres,
    required double headingDeg,
    required Duration duration,
  }) async {
    final to = groundOffset(
      lat: _lat,
      lng: _lng,
      metres: metres,
      headingDeg: headingDeg,
    );
    await ease(lat: to.lat, lng: to.lng, duration: duration);
  }

  /// A bearing change of [degrees], split into steps no larger than a
  /// quarter turn. The engine takes the shortest arc to a bearing target, so
  /// a single full turn would resolve to no rotation at all; chained
  /// retargets carry their own angular velocity, so the steps read as one
  /// continuous spin. A [kInterLegRest] separates the steps, so a multi-step
  /// turn still leaves frames for a reselect and a marker fade-in mid-spin
  /// rather than only after the whole turn closes.
  Future<void> rotateBy(double degrees, Duration duration) async {
    final steps = max(1, (degrees.abs() / 90).ceil());
    final step = degrees / steps;
    final each = Duration(microseconds: duration.inMicroseconds ~/ steps);
    for (var i = 0; i < steps; i++) {
      await ease(bearing: _bearing + step, duration: each);
      if (i < steps - 1) await rest();
    }
  }

  /// A programmatic fling, given [kFlingWindow] to decay before the move
  /// closes. The landing pose is nobody's script, so the tracked pose is
  /// re-read from the engine afterwards.
  Future<void> fling({
    double panX = 0,
    double panY = 0,
    double bearing = 0,
  }) async {
    await _real(() async {
      hooks.fling(panX: panX, panY: panY, bearing: bearing);
      await Future<void>.delayed(scaled(kFlingWindow));
    });
    final pose = hooks.view?.pose;
    if (pose == null) return;
    _lat = pose.lat;
    _lng = pose.lng;
    _zoom = pose.zoom;
    _bearing = pose.bearing;
    _pitch = pose.pitch;
  }

  /// Drills into [seed] exactly as a tap on it would, frames the sheet, then
  /// holds the move open for [kDrillFlightWindow] — the subdivision lands
  /// well before the camera does, and the flight is the interesting part.
  Future<void> drillInto(String seed) => _real(() async {
    await hooks.drillIntoCluster(seed);
    await hooks.settleToMedium();
    await Future<void>.delayed(scaled(kDrillFlightWindow));
  });

  /// Pops the panel stack back to a bare map, bounded rather than
  /// "while not empty" so a declined pop can't spin here forever.
  Future<void> drillOut() async {
    await _real(() async {
      for (var i = 0; i < 12; i++) {
        if (container.read(panelStackProvider).isEmpty) break;
        container.read(panelStackProvider.notifier).pop();
        await Future<void>.delayed(const Duration(milliseconds: 90));
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
  }

  Map<String, Object?> _pose(String type, Duration duration) => {
    'type': type,
    'duration_ms': duration.inMilliseconds,
    'pitch': _pitch,
    'zoom': _zoom,
    'bearing': _bearing,
  };
}

// ── Sections ──────────────────────────────────────────────────────────────

/// The sweep's pan legs at each zoom tier trace a right triangle rather than
/// three one-way legs: east, then south, then a return northwest closing the
/// loop exactly back to the tier's own start point. That makes the leg after
/// south — distance `d·√2` from the tier's start — the sweep's one farthest
/// point, everywhere else on the path is closer to the dataset centre than
/// that. Sizing `d` (in `_panZoom`) against [safeTravelRadiusMetres] at the
/// tier's own zoom keeps that farthest point's whole viewport inside
/// [kDataRadiusMetres], and returning to the start each tier means the next
/// tier — and the final zoom back to baseline — never inherits drift.
const Duration _kSweepEastEase = Duration(milliseconds: 800);
const Duration _kSweepSouthEase = Duration(seconds: 1);
const Duration _kSweepReturnEase = Duration(milliseconds: 800);

/// The two zoom transition speeds the sweep logs as moves of their own.
const Duration _kZoomEase = Duration(milliseconds: 1500);
const Duration _kZoomFastEase = Duration(milliseconds: 600);

/// Distance the excursion leaves the test area by, and returns along —
/// comfortably more than double [kDataRadiusMetres] so the whole viewport
/// clears the dataset disc regardless of device screen size, at the
/// baseline's own zoom/pitch. The return leg is the same distance in
/// reverse: linear in time, so it re-enters [kDataRadiusMetres] of the
/// centre at `1 - 1/2.4 ≈ 58%` of the way through — comfortably before the
/// leg, and the move, ends.
const double _kExcursionMetres = kDataRadiusMetres * 2.4;
const Duration _kExcursionEase = Duration(milliseconds: 1500);

/// The three rotations, at the baseline's flat pitch. Bearing-only — the
/// camera centre never moves — so no travel budget applies here.
const Duration _kRotateQuarterEase = Duration(milliseconds: 1500);
const Duration _kRotateHalfEase = Duration(seconds: 2);
const Duration _kRotateFullEase = Duration(seconds: 3);

/// Tilts the compact pan+rotate set is repeated at. 70 is the engine's own
/// pitch ceiling (`Camera::MAX_PITCH_DEG` in map-patina's `camera.rs`, not
/// exposed to Dart), above the app's 60° control cap on purpose — the
/// harness drives the engine directly. Named here once so the deep-zoom hold
/// below can reuse it as "maximum pitch" rather than repeating the literal.
const List<double> _kPitchTiers = [45, 60, 70];
double get _kEnginePitchCeilingDegrees => _kPitchTiers.last;
const Duration _kPitchEase = Duration(milliseconds: 800);

/// Heading each tier's pan takes — alternating east/west/east rather than
/// three same-direction legs, so the section's net drift after all three
/// tiers is one leg's worth, not three stacked ones. The distance itself is
/// computed per tier in `_pitchTiers` against [safeTravelRadiusMetres] at
/// the section's fixed zoom ([kBaselineZoom], unchanged by any pitch move),
/// so every point on every leg — the endpoints are each tier's extremes,
/// since a straight ease is monotonic in distance from a fixed point — stays
/// inside the safe travel bound.
const List<double> _kPitchTierPanHeadings = [90, 270, 90];
const Duration _kPitchTierPanEase = Duration(milliseconds: 800);
const Duration _kPitchTierRotateEase = Duration(milliseconds: 1200);

/// Recentres over the dataset (reversing the last tier's net +1 leg of
/// drift) before the deep-zoom hold sequence below, which needs to start
/// centred on the dataset rather than wherever the tier loop's alternation
/// happened to leave off.
const Duration _kRecentreEase = Duration(milliseconds: 800);

/// "Zoom in deep" — the first leg of the deep-zoom hold sequence.
const Duration _kDeepZoomEase = Duration(milliseconds: 1200);

/// "Pull back out to just inside the hysteresis barrier" — a short ease
/// since the zoom delta itself is small (the whole hysteresis tolerance band
/// spans a fraction of one zoom level this deep).
const Duration _kHoldPullbackEase = Duration(milliseconds: 600);

/// Second-deepest cluster bin: one step coarser than the very finest
/// ([kMaxZoomBin]). The deep-zoom hold targets this one rather than the
/// absolute deepest so its zoom sits clear of [kMaxZoom]'s hard clamp and
/// the generated boundary table's own extrapolated-edge case, instead of
/// riding either.
final int _kDeepZoomBin = kMaxZoomBin - 1;

/// "Zoom in deep": the zoom at [_kDeepZoomBin]'s own geometric centre.
final double _kDeepZoom = zoomForBin(_kDeepZoomBin);

/// The effective distance at [_kDeepZoomBin]'s coarser edge — see
/// [binOuterBoundaryMetres]. Pulling back to exactly this distance is "just
/// inside the bin's hysteresis barrier": [binForDistance] only flips to the
/// coarser neighbour once the camera clears this boundary by
/// [kClusterBinHysteresisTolerance], so sitting right at the boundary itself
/// leaves the whole tolerance band as headroom before an actual crossing.
final double _kHoldBoundaryMetres = binOuterBoundaryMetres(_kDeepZoomBin);

/// "Pull back out to just inside the hysteresis barrier": the zoom that
/// lands the camera at [_kHoldBoundaryMetres]. Every deep-zoom-hold move —
/// the small pans, the look-around, the central rotation, and both wobbles'
/// anchor — plays from here.
final double _kHoldZoom = zoomForEffectiveDistance(_kHoldBoundaryMetres);

/// Fraction of the held viewport's own half-extent a small pan or
/// look-around leg covers at [_kHoldZoom] — comfortably inside frame at a
/// zoom where the whole viewport spans only tens of metres.
const double _kHeldPanFraction = 0.4;
const Duration _kHeldPanEase = Duration(milliseconds: 500);
const Duration _kHeldRotateEase = Duration(milliseconds: 2500);

/// How far inside [kClusterBinHysteresisTolerance]'s own band the
/// no-crossing wobble swings, as a fraction of the tolerance — 0.5 means its
/// outer edge sits halfway to the decisive flip point, so the whole
/// out-and-back leg stays inside the band by construction and never brushes
/// the crossing itself.
const double _kInsideWobbleToleranceFraction = 0.5;

/// How far past [kClusterBinHysteresisTolerance] the crossing wobble swings,
/// as a multiple of the tolerance — comfortably past [binForDistance]'s own
/// decisive-crossing requirement so every out/in leg reliably flips the bin
/// rather than riding the edge.
const double _kAcrossWobbleToleranceMultiple = 2.0;

/// Out-and-back repeats the crossing wobble runs — "two or three times".
const int _kAcrossWobbleCycles = 3;
const Duration _kWobbleEase = Duration(milliseconds: 400);

double get _kInsideWobbleOuterZoom => zoomForEffectiveDistance(
  _kHoldBoundaryMetres *
      (1 + kClusterBinHysteresisTolerance * _kInsideWobbleToleranceFraction),
);
double get _kInsideWobbleInnerZoom => zoomForEffectiveDistance(
  _kHoldBoundaryMetres *
      (1 - kClusterBinHysteresisTolerance * _kInsideWobbleToleranceFraction),
);
double get _kAcrossWobbleOuterZoom => zoomForEffectiveDistance(
  _kHoldBoundaryMetres *
      (1 + kClusterBinHysteresisTolerance * _kAcrossWobbleToleranceMultiple),
);
double get _kAcrossWobbleInnerZoom => zoomForEffectiveDistance(
  _kHoldBoundaryMetres *
      (1 - kClusterBinHysteresisTolerance * _kAcrossWobbleToleranceMultiple),
);

/// Fling velocities as a fraction of the viewport's own width per second, so
/// a fling covers the same ground on any screen.
const List<double> _kFlingViewportsPerSecond = [2.0, 5.0, 3.5];
const double _kRotateFlingDegreesPerSecond = 180;

/// Drill in/out cycles, and the compound section's own set.
const int _kDrillCycles = 2;
const double _kCompoundPitch = 55;
const double _kCompoundRotateDegrees = 60;
const Duration _kCompoundPanEase = Duration(seconds: 3);
const Duration _kCompoundZoomEase = Duration(milliseconds: 1500);
const Duration _kStaticHold = Duration(seconds: 20);

/// Every section by name — what [selectedSections] validates a `MOVES`
/// selection against, and what the run plays.
final Map<String, Future<void> Function(MoveRunner)> sectionRunners = {
  'pan_zoom': _panZoom,
  'excursion': _excursion,
  'rotations': _rotations,
  'pitch_tiers': _pitchTiers,
  'fling': _fling,
  'drills': _drills,
  'parallel_drills': _parallelDrills,
  'compound': _compound,
  'static_hold': _staticHold,
};

Future<void> _panZoom(MoveRunner run) async {
  final tiers = [
    kBaselineZoom,
    zoomForBinStepsOut(kBaselineZoom, 1),
    zoomForBinStepsOut(kBaselineZoom, 2),
  ];
  for (var tier = 0; tier < tiers.length; tier++) {
    final zoom = tiers[tier];
    if (tier > 0) {
      await run.move(
        'zoom ${tiers[tier - 1].toStringAsFixed(2)}'
        '→${zoom.toStringAsFixed(2)} over ${_kZoomEase.inMilliseconds}ms '
        '(bin step $tier out)',
        {
          ...run._pose('zoom', _kZoomEase),
          'zoom_from': tiers[tier - 1],
          'zoom_to': zoom,
          'bin_steps_out': tier,
        },
        () => run.ease(zoom: zoom, duration: _kZoomEase),
      );
    }
    // Sized against this tier's own viewport (see the comment at
    // `_kSweepEastEase`): east then south walk away from the dataset centre,
    // and the return leg — magnitude `d·√2`, heading northwest — closes the
    // loop exactly back to where the tier started.
    final d =
        safeTravelRadiusMetres(
          zoom: zoom,
          viewport: run.viewport,
          latDeg: run._lat,
        ) /
        sqrt2;
    for (final leg in [
      (d, 90.0, _kSweepEastEase, 'east'),
      (d, 180.0, _kSweepSouthEase, 'south'),
      (
        d * sqrt2,
        315.0,
        _kSweepReturnEase,
        'northwest (return leg, closes the loop)',
      ),
    ]) {
      final (metres, heading, duration, compass) = leg;
      await run.move(
        'pan ${metres.toStringAsFixed(0)}m $compass over '
        '${duration.inMilliseconds}ms (zoom ${zoom.toStringAsFixed(2)})',
        {
          ...run._pose('pan', duration),
          'distance_m': metres,
          'heading_deg': heading,
        },
        () => run.pan(metres: metres, headingDeg: heading, duration: duration),
      );
    }
  }
  await run.move(
    'zoom ${tiers.last.toStringAsFixed(2)}→${kBaselineZoom.toStringAsFixed(2)} '
    'over ${_kZoomFastEase.inMilliseconds}ms (fast)',
    {
      ...run._pose('zoom', _kZoomFastEase),
      'zoom_from': tiers.last,
      'zoom_to': kBaselineZoom,
      'fast': true,
    },
    () => run.ease(zoom: kBaselineZoom, duration: _kZoomFastEase),
  );
}

Future<void> _excursion(MoveRunner run) async {
  for (final leg in [(90.0, 'out'), (270.0, 'back')]) {
    final (heading, direction) = leg;
    await run.move(
      'pan ${_kExcursionMetres.toStringAsFixed(0)}m $direction of the area '
      'over ${_kExcursionEase.inMilliseconds}ms',
      {
        ...run._pose('pan', _kExcursionEase),
        'distance_m': _kExcursionMetres,
        'heading_deg': heading,
        'leg': direction,
      },
      () => run.pan(
        metres: _kExcursionMetres,
        headingDeg: heading,
        duration: _kExcursionEase,
      ),
    );
  }
}

Future<void> _rotations(MoveRunner run) async {
  for (final turn in [
    (90.0, _kRotateQuarterEase),
    (-180.0, _kRotateHalfEase),
    (360.0, _kRotateFullEase),
  ]) {
    final (degrees, duration) = turn;
    final from = run._bearing;
    await run.move(
      'rotate bearing ${from.toStringAsFixed(0)}'
      '→${(from + degrees).toStringAsFixed(0)} over '
      '${duration.inMilliseconds}ms (pitch ${run._pitch.toStringAsFixed(0)}, '
      'zoom ${run._zoom.toStringAsFixed(2)})',
      {
        ...run._pose('rotate', duration),
        'bearing_from': from,
        'bearing_to': from + degrees,
        'degrees': degrees,
      },
      () => run.rotateBy(degrees, duration),
    );
  }
}

Future<void> _pitchTiers(MoveRunner run) async {
  for (var tier = 0; tier < _kPitchTiers.length; tier++) {
    final pitch = _kPitchTiers[tier];
    await run.move(
      'pitch ${run._pitch.toStringAsFixed(0)}→${pitch.toStringAsFixed(0)} '
      'over ${_kPitchEase.inMilliseconds}ms',
      {...run._pose('pitch', _kPitchEase), 'pitch_to': pitch},
      () => run.ease(pitch: pitch, duration: _kPitchEase),
    );
    // Distance computed against the section's own fixed zoom (pitch moves
    // never change it) — see the heading comment at
    // `_kPitchTierPanHeadings`. The alternating heading keeps the whole
    // section's net drift to one leg's worth after all three tiers.
    final heading = _kPitchTierPanHeadings[tier];
    final compass = heading == 90 ? 'east' : 'west';
    final panMetres = safeTravelRadiusMetres(
      zoom: run._zoom,
      viewport: run.viewport,
      latDeg: run._lat,
    );
    await run.move(
      'pan ${panMetres.toStringAsFixed(0)}m $compass over '
      '${_kPitchTierPanEase.inMilliseconds}ms '
      '(pitch ${pitch.toStringAsFixed(0)})',
      {
        ...run._pose('pan', _kPitchTierPanEase),
        'distance_m': panMetres,
        'heading_deg': heading,
      },
      () => run.pan(
        metres: panMetres,
        headingDeg: heading,
        duration: _kPitchTierPanEase,
      ),
    );
    await run.move(
      'rotate bearing +90 over ${_kPitchTierRotateEase.inMilliseconds}ms '
      '(pitch ${pitch.toStringAsFixed(0)})',
      {
        ...run._pose('rotate', _kPitchTierRotateEase),
        'bearing_from': run._bearing,
        'bearing_to': run._bearing + 90,
        'degrees': 90,
      },
      () => run.rotateBy(90, _kPitchTierRotateEase),
    );
  }

  // The tier loop's alternation (east/west/east) nets one leg of eastward
  // drift — recentre before the deep-zoom hold, which needs to start over
  // the dataset rather than wherever that drift happened to leave off.
  final recentreMetres = safeTravelRadiusMetres(
    zoom: run._zoom,
    viewport: run.viewport,
    latDeg: run._lat,
  );
  await run.move(
    'pan ${recentreMetres.toStringAsFixed(0)}m west over '
    '${_kRecentreEase.inMilliseconds}ms — recentres over the dataset before '
    'the deep-zoom hold',
    {
      ...run._pose('pan', _kRecentreEase),
      'distance_m': recentreMetres,
      'heading_deg': 270,
    },
    () => run.pan(
      metres: recentreMetres,
      headingDeg: 270,
      duration: _kRecentreEase,
    ),
  );

  // Deep-zoom, maximum-density hold: zoom in to the second-deepest cluster
  // bin, pull back to just inside its hysteresis barrier, then work that
  // held state at the engine's max pitch — small pans, a look-around, and a
  // central rotation so the whole horizon reads as clusters — before the two
  // zoom wobbles that close the section.
  final fromZoom = run._zoom;
  await run.move(
    'zoom ${fromZoom.toStringAsFixed(2)}→${_kDeepZoom.toStringAsFixed(2)} '
    'into bin $_kDeepZoomBin (second-deepest cluster bin) over '
    '${_kDeepZoomEase.inMilliseconds}ms',
    {
      ...run._pose('zoom', _kDeepZoomEase),
      'zoom_from': fromZoom,
      'zoom_to': _kDeepZoom,
      'bin': _kDeepZoomBin,
    },
    () => run.ease(zoom: _kDeepZoom, duration: _kDeepZoomEase),
  );
  await run.move(
    'zoom ${_kDeepZoom.toStringAsFixed(2)}→${_kHoldZoom.toStringAsFixed(2)} '
    'back to just inside bin $_kDeepZoomBin\'s hysteresis barrier over '
    '${_kHoldPullbackEase.inMilliseconds}ms',
    {
      ...run._pose('zoom', _kHoldPullbackEase),
      'zoom_from': _kDeepZoom,
      'zoom_to': _kHoldZoom,
      'bin': _kDeepZoomBin,
    },
    () => run.ease(zoom: _kHoldZoom, duration: _kHoldPullbackEase),
  );

  final heldPanNorthSouth =
      _kHeldPanFraction *
      viewportHalfExtentMetres(
        zoom: _kHoldZoom,
        pixelSpan: run.viewport.height,
        latDeg: run._lat,
      );
  await run.move(
    'small pan ${heldPanNorthSouth.toStringAsFixed(1)}m north then south '
    'over ${_kHeldPanEase.inMilliseconds}ms each — held at bin '
    '$_kDeepZoomBin, pitch ${run._pitch.toStringAsFixed(0)} (heavily zoomed, '
    'so a small distance is correct)',
    {
      ...run._pose('pan', _kHeldPanEase),
      'distance_m': heldPanNorthSouth,
      'bin': _kDeepZoomBin,
    },
    () async {
      await run.pan(
        metres: heldPanNorthSouth,
        headingDeg: 0,
        duration: _kHeldPanEase,
      );
      await run.rest();
      await run.pan(
        metres: heldPanNorthSouth,
        headingDeg: 180,
        duration: _kHeldPanEase,
      );
    },
  );

  final heldPanEastWest =
      _kHeldPanFraction *
      viewportHalfExtentMetres(
        zoom: _kHoldZoom,
        pixelSpan: run.viewport.width,
        latDeg: run._lat,
      );
  await run.move(
    'look around: pan ${heldPanEastWest.toStringAsFixed(1)}m east then west '
    'over ${_kHeldPanEase.inMilliseconds}ms each — held at bin '
    '$_kDeepZoomBin, pitch ${run._pitch.toStringAsFixed(0)}',
    {
      ...run._pose('pan', _kHeldPanEase),
      'distance_m': heldPanEastWest,
      'bin': _kDeepZoomBin,
    },
    () async {
      await run.pan(
        metres: heldPanEastWest,
        headingDeg: 90,
        duration: _kHeldPanEase,
      );
      await run.rest();
      await run.pan(
        metres: heldPanEastWest,
        headingDeg: 270,
        duration: _kHeldPanEase,
      );
    },
  );

  await run.move(
    'rotate bearing 0→360 over ${_kHeldRotateEase.inMilliseconds}ms in '
    'place — held cluster fills the horizon at max pitch '
    '${_kEnginePitchCeilingDegrees.toStringAsFixed(0)}',
    {
      ...run._pose('rotate', _kHeldRotateEase),
      'bearing_from': run._bearing,
      'bearing_to': run._bearing + 360,
      'degrees': 360,
      'bin': _kDeepZoomBin,
    },
    () => run.rotateBy(360, _kHeldRotateEase),
  );

  await run.move(
    'zoom wobble inside bin (no crossing) — reveals zoom-in never re-picks: '
    'bin $_kDeepZoomBin held throughout, '
    '${_kHoldZoom.toStringAsFixed(3)}→${_kInsideWobbleOuterZoom.toStringAsFixed(3)}'
    '→${_kInsideWobbleInnerZoom.toStringAsFixed(3)} over '
    '${_kWobbleEase.inMilliseconds}ms each leg',
    {
      ...run._pose('zoom', _kWobbleEase),
      'zoom_hold': _kHoldZoom,
      'zoom_out': _kInsideWobbleOuterZoom,
      'zoom_in': _kInsideWobbleInnerZoom,
      'bin': _kDeepZoomBin,
      'crosses': false,
    },
    () async {
      await run.ease(zoom: _kInsideWobbleOuterZoom, duration: _kWobbleEase);
      await run.rest();
      await run.ease(zoom: _kInsideWobbleInnerZoom, duration: _kWobbleEase);
    },
  );

  await run.move(
    'zoom wobble across bin transition: crosses bin $_kDeepZoomBin/'
    '${_kDeepZoomBin - 1} $_kAcrossWobbleCycles times, '
    '${_kHoldZoom.toStringAsFixed(3)}→${_kAcrossWobbleOuterZoom.toStringAsFixed(3)}'
    '→${_kAcrossWobbleInnerZoom.toStringAsFixed(3)} over '
    '${_kWobbleEase.inMilliseconds}ms each leg',
    {
      ...run._pose('zoom', _kWobbleEase),
      'zoom_out': _kAcrossWobbleOuterZoom,
      'zoom_in': _kAcrossWobbleInnerZoom,
      'bin_inside': _kDeepZoomBin,
      'bin_outside': _kDeepZoomBin - 1,
      'cycles': _kAcrossWobbleCycles,
      'crosses': true,
    },
    () async {
      for (var i = 0; i < _kAcrossWobbleCycles; i++) {
        await run.ease(zoom: _kAcrossWobbleOuterZoom, duration: _kWobbleEase);
        await run.rest();
        await run.ease(zoom: _kAcrossWobbleInnerZoom, duration: _kWobbleEase);
        if (i < _kAcrossWobbleCycles - 1) await run.rest();
      }
    },
  );
}

Future<void> _fling(MoveRunner run) async {
  final base = run.viewport.width;
  for (var i = 0; i < _kFlingViewportsPerSecond.length; i++) {
    final speed = _kFlingViewportsPerSecond[i] * base;
    // Alternating axes and signs: cardinal, cardinal back, then diagonal —
    // and the reversals keep the camera inside the test area without an
    // unlogged recentre between flings.
    final (panX, panY, axis) = switch (i) {
      0 => (speed, 0.0, '+x'),
      1 => (-speed, 0.0, '-x'),
      _ => (speed * 0.7, speed * 0.7, '+x+y'),
    };
    await run.move(
      'fling $axis at ${speed.toStringAsFixed(0)} px/s',
      {
        ...run._pose('fling', kFlingWindow),
        'pan_x': panX,
        'pan_y': panY,
        'viewports_per_second': _kFlingViewportsPerSecond[i],
      },
      () => run.fling(panX: panX, panY: panY),
    );
  }
  await run.move(
    'rotate fling at ${_kRotateFlingDegreesPerSecond.toStringAsFixed(0)} deg/s',
    {
      ...run._pose('fling', kFlingWindow),
      'bearing_deg_per_second': _kRotateFlingDegreesPerSecond,
    },
    () => run.fling(bearing: _kRotateFlingDegreesPerSecond),
  );
}

Future<void> _drills(MoveRunner run) async {
  final spread = run.hooks.rankSpreadSeedIds();
  if (spread.isEmpty) return;
  for (var cycle = 0; cycle < _kDrillCycles; cycle++) {
    final seed = spread[cycle % spread.length];
    await run.move('drill into cluster $seed (cycle ${cycle + 1})', {
      ...run._pose('drill', Duration.zero),
      'seed': seed,
      'direction': 'in',
    }, () => run.drillInto(seed));
    await run.move('drill out to bare map (cycle ${cycle + 1})', {
      ...run._pose('drill', Duration.zero),
      'direction': 'out',
    }, run.drillOut);
  }
}

Future<void> _parallelDrills(MoveRunner run) async {
  final spread = run.hooks.rankSpreadSeedIds();
  if (spread.length < 2) return;
  await run.move(
    'drill into cluster ${spread.first} to open the ghost level',
    {
      ...run._pose('drill', Duration.zero),
      'seed': spread.first,
      'direction': 'in',
    },
    () => run.drillInto(spread.first),
  );
  for (final seed in spread.skip(1)) {
    await run.move(
      'transfer drill root to ghost $seed (same level)',
      {...run._pose('drill', Duration.zero), 'seed': seed, 'direction': 'peer'},
      () => run._real(() async {
        await run.hooks.transferToGhost(seed);
        await Future<void>.delayed(scaled(kDrillFlightWindow));
      }),
    );
  }
  await run.move('drill out to bare map', {
    ...run._pose('drill', Duration.zero),
    'direction': 'out',
  }, run.drillOut);
}

Future<void> _compound(MoveRunner run) async {
  await run.move(
    'pitch 0→${_kCompoundPitch.toStringAsFixed(0)} over '
    '${_kPitchEase.inMilliseconds}ms',
    {...run._pose('pitch', _kPitchEase), 'pitch_to': _kCompoundPitch},
    () => run.ease(pitch: _kCompoundPitch, duration: _kPitchEase),
  );
  // Single, one-way leg — its own endpoint is the worst point, so it's sized
  // directly against the safe travel radius at the pan's own zoom (baseline;
  // the mid-pan zoom-out below happens only after this leg lands).
  final compoundPanMetres = safeTravelRadiusMetres(
    zoom: run._zoom,
    viewport: run.viewport,
    latDeg: run._lat,
  );
  await run.move(
    'pan ${compoundPanMetres.toStringAsFixed(0)}m east while rotating '
    '+${_kCompoundRotateDegrees.toStringAsFixed(0)} over '
    '${_kCompoundPanEase.inMilliseconds}ms, one bin step out mid-pan',
    {
      ...run._pose('compound', _kCompoundPanEase),
      'distance_m': compoundPanMetres,
      'heading_deg': 90,
      'degrees': _kCompoundRotateDegrees,
      'zoom_to': zoomForBinStepsOut(kBaselineZoom, 1),
    },
    () async {
      final to = groundOffset(
        lat: run._lat,
        lng: run._lng,
        metres: compoundPanMetres,
        headingDeg: 90,
      );
      await run.ease(
        lat: to.lat,
        lng: to.lng,
        bearing: run._bearing + _kCompoundRotateDegrees,
        duration: _kCompoundPanEase,
      );
      await run.rest();
      await run.ease(
        zoom: zoomForBinStepsOut(kBaselineZoom, 1),
        duration: _kCompoundZoomEase,
      );
    },
  );
  final spread = run.hooks.rankSpreadSeedIds();
  if (spread.isNotEmpty) {
    await run.move(
      'drill into cluster ${spread.first} under pitch',
      {
        ...run._pose('drill', Duration.zero),
        'seed': spread.first,
        'direction': 'in',
      },
      () => run.drillInto(spread.first),
    );
    await run.move('drill out to bare map', {
      ...run._pose('drill', Duration.zero),
      'direction': 'out',
    }, run.drillOut);
  }
  final speed = _kFlingViewportsPerSecond.first * run.viewport.width;
  await run.move(
    'fling +x at ${speed.toStringAsFixed(0)} px/s under pitch',
    {...run._pose('fling', kFlingWindow), 'pan_x': speed, 'pan_y': 0},
    () => run.fling(panX: speed),
  );
}

Future<void> _staticHold(MoveRunner run) async {
  await run.move(
    'hold still at baseline for ${_kStaticHold.inMilliseconds}ms',
    {...run._pose('static', _kStaticHold)},
    () => run._wait(scaled(_kStaticHold)),
  );
}
