/// Device-only marker-load profiling run: boots a live map, plays the
/// scripted movements in `marker_profile_moves.dart`, and hands the whole
/// run back to the host as one JSONL payload (schema in
/// `logviewer/FORMAT.md`). Nothing is asserted about performance — the run's
/// product is the log.
///
/// Also spans the engine's own `PATINA_PERF` per-frame log (map-ffi's
/// `map_set_perf_logging`/`map_set_perf_log_path`) across the same run --
/// this profiler sees nothing once a frame enters the engine's own render
/// path, and a raster-thread stall with zero marker events is entirely in
/// there. Written to a device-local file for the run's duration, then read
/// back and handed to the host alongside the JSONL (see
/// `test_driver/marker_profile_driver.dart`'s doc header for how the two
/// relate).
///
/// Read-only by construction: nothing here publishes, saves or deletes, so a
/// run leaves no post and no draft behind.
///
/// Drive with (all movements, profile mode, iPhone 16 sim):
/// ```
/// flutter drive \
///   --driver=test_driver/marker_profile_driver.dart \
///   --target=integration_test/marker_profile_test.dart \
///   -d <device-id> --profile \
///   --dart-define=MARKER_PROFILE=true \
///   --dart-define=RUN_LABEL=baseline \
///   --dart-define=MOVES=all \
///   --dart-define=SPEED=1 \
///   --dart-define=RUN_DEVICE="iPhone 16 sim" \
///   --dart-define=RUN_FRONTEND_SHA=$(git -C . rev-parse --short HEAD) \
///   --dart-define=RUN_FRONTEND_DIRTY=$(git -C . diff --quiet && echo false || echo true) \
///   --dart-define=RUN_MAP_PATINA_SHA=$(git -C ../map-patina rev-parse --short HEAD) \
///   --dart-define=RUN_MAP_PATINA_DIRTY=$(git -C ../map-patina diff --quiet && echo false || echo true)
/// ```
/// One movement only: `--dart-define=MOVES=rotations`. Same movements at
/// four times the speed: `--dart-define=SPEED=4`. The static hold is its own
/// run: `--dart-define=MOVES=static_hold`.
library;

import 'dart:io' show File, Platform;

import 'package:flutter/foundation.dart'
    show kDebugMode, kProfileMode, kReleaseMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:map_patina/map_patina.dart' show MapPatina, MapPatinaState;
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show kDefaultCandidacyQuadPaddingFactor;
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/features/map/cluster_media_cache_provider.dart'
    show kDefaultThumbnailRetryAfter, kPreviewImageCacheCap;
import 'package:geo_social/features/map/map_camera_driver.dart';
import 'package:geo_social/features/map/map_scene_provider.dart'
    show kSceneCullQuadPaddingFactor;
import 'package:geo_social/features/map/ui/camera_control_glyphs.dart'
    show kPitchGlyphMaxTiltDegrees;
import 'package:geo_social/features/map/ui/map_screen/marker_overlay.dart'
    show
        kMarkerAppearanceFadeDuration,
        kMarkerCardCullMarginPx,
        kMarkerDotCullMarginPx,
        kParitySampleMarkers;

import './marker_profile_moves.dart';
import './scheduling_probe.dart';

/// Free-text run label, also the middle field of the run's filename.
const String _kRunLabel = String.fromEnvironment(
  'RUN_LABEL',
  defaultValue: 'run',
);

/// Device name for the run header. The app cannot ask the host what it is
/// running on, so the runner supplies it; without one the header falls back
/// to what `dart:io` can say for itself.
const String _kRunDevice = String.fromEnvironment('RUN_DEVICE');

/// Repo HEADs at build time — the app cannot ask git, so the runner injects
/// both, with the dirty flags that say whether the SHA is the whole story.
const String _kFrontendSha = String.fromEnvironment(
  'RUN_FRONTEND_SHA',
  defaultValue: 'unknown',
);
const String _kFrontendDirty = String.fromEnvironment(
  'RUN_FRONTEND_DIRTY',
  defaultValue: 'false',
);
const String _kMapPatinaSha = String.fromEnvironment(
  'RUN_MAP_PATINA_SHA',
  defaultValue: 'unknown',
);
const String _kMapPatinaDirty = String.fromEnvironment(
  'RUN_MAP_PATINA_DIRTY',
  defaultValue: 'false',
);

/// Ceiling on one whole run — `all` at speed 1 is minutes, and the default
/// per-test timeout would cut it off mid-section.
const Timeout _kRunTimeout = Timeout(Duration(minutes: 30));

/// Refresh rate assumed when the platform reports none, so the viewer still
/// has a frame budget to judge severity against.
const double _kFallbackRefreshHz = 60;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The engine texture mounts via the app's own setState after the engine
  // handshake, and every driven move is an engine-side ease — the default
  // frame policy renders only pumped frames, so app-scheduled ones must be
  // honoured or nothing actually moves between records.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('scripted movements produce one profiling run', (tester) async {
    expect(
      markerProfiler.enabled,
      isTrue,
      reason:
          'the profiler is compiled out — pass '
          '--dart-define=MARKER_PROFILE=true, or the run records no frames',
    );
    await dotenv.load(fileName: '.env');

    final probe = FaultProbe('PROFILE');
    probe.installErrorHook();
    final (:container, :hooks) = await bootMapScreen(tester, probe: probe);

    final sections = selectedSections();
    expect(
      sections,
      isNotEmpty,
      reason:
          'MOVES="$kMovesSelection" selected no known section; '
          'known sections are ${sectionRunners.keys.join(", ")}',
    );

    // Seconds precision in the filename stamp, so same-day runs with the
    // same label never overwrite each other; the header keeps the plain date.
    final started = DateTime.now().toIso8601String();
    final date = started.substring(0, 10);
    final stamp = started
        .substring(0, 19)
        .replaceAll(':', '')
        .replaceAll('T', '_');

    // The engine has no test-hooks seam of its own (see this file's doc
    // header) -- `MapPatinaState` is reached the same way `viewport` below
    // reaches it, through the widget the harness already knows is mounted.
    final engineState = tester.state<MapPatinaState>(find.byType(MapPatina));
    final enginePerfLogPath =
        '${(await getTemporaryDirectory()).path}/marker_profile_engine_perf.log';
    engineState.setPerfLogPath(enginePerfLogPath);
    engineState.setPerfLogging(true);

    markerProfiler.startRun(
      device: _device(),
      mode: _buildMode(),
      refreshHz: _refreshHz(),
      frontendSha: _kFrontendSha,
      frontendDirty: _kFrontendDirty == 'true',
      mapPatinaSha: _kMapPatinaSha,
      mapPatinaDirty: _kMapPatinaDirty == 'true',
      tunables: _tunables(),
      date: date,
      label: _kRunLabel,
      speed: kSpeedMultiplier,
      moves: sections,
    );

    final run = MoveRunner(
      tester: tester,
      hooks: hooks,
      container: container,
      viewport: tester.getSize(find.byType(MapPatina)),
    );
    for (final name in sections) {
      await run.baselineReset();
      await run.section(name, () => sectionRunners[name]!(run));
    }

    markerProfiler.endRun();
    markerProfiler.logSummary();
    // Off before the read-back, so the file this reads is never mid-write --
    // `perf_line` flushes every line as it's written (map-ffi's `perf.rs`),
    // so nothing further is needed to make it durable.
    engineState.setPerfLogging(false);
    final enginePerfLogFile = File(enginePerfLogPath);
    final enginePerfLog = enginePerfLogFile.existsSync()
        ? await enginePerfLogFile.readAsString()
        : '';

    binding.reportData = {
      'markerProfileJsonl': markerProfiler.toJsonl(),
      'markerProfileFilename':
          '${stamp}_${_slug(_kRunLabel)}_$_kFrontendSha.jsonl',
      'enginePerfLog': enginePerfLog,
    };

    probe.failIfFaulted('the profiling run');
  }, timeout: _kRunTimeout);
}

String _device() => _kRunDevice.isNotEmpty
    ? _kRunDevice
    : '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';

String _buildMode() => kDebugMode
    ? 'debug'
    : kProfileMode
    ? 'profile'
    : kReleaseMode
    ? 'release'
    : 'unknown';

double _refreshHz() {
  final views = WidgetsBinding.instance.platformDispatcher.views;
  if (views.isEmpty) return _kFallbackRefreshHz;
  final rate = views.first.display.refreshRate;
  return rate > 0 ? rate : _kFallbackRefreshHz;
}

/// Filename-safe form of a free-text label.
String _slug(String label) =>
    label.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');

/// Every tunable a run's numbers are only comparable within, read from the
/// named constants themselves so a retune shows up in the header rather than
/// silently changing what two runs mean.
Map<String, Object?> _tunables() => {
  'kCullPadFraction': kCullPadFraction,
  'kCullTriggerMarginFraction': kCullTriggerMarginFraction,
  'kLiveCameraMarginFraction': kLiveCameraMarginFraction,
  'kLiveCameraMinPublishIntervalMs':
      kLiveCameraMinPublishInterval.inMilliseconds,
  'kDefaultPreviewBudget': kDefaultPreviewBudget,
  'kDefaultStickinessMargin': kDefaultStickinessMargin,
  'kSpacingMinTiltDegrees': kSpacingMinTiltDegrees,
  'kSpacingFarFieldFraction': kSpacingFarFieldFraction,
  'kSpacingMaxOverlapFraction': kSpacingMaxOverlapFraction,
  'kDefaultCandidacyQuadPaddingFactor': kDefaultCandidacyQuadPaddingFactor,
  'kSceneCullQuadPaddingFactor': kSceneCullQuadPaddingFactor,
  'kPitchGlyphMaxTiltDegrees': kPitchGlyphMaxTiltDegrees,
  'kClusterPx': kClusterPx,
  'kClusterBinRatio': kClusterBinRatio,
  'kClusterBinHysteresisTolerance': kClusterBinHysteresisTolerance,
  'kClusterBinMinMetres': kClusterBinMinMetres,
  'kClusterBinMaxMetres': kClusterBinMaxMetres,
  'kClusterBinBoundariesMetres': kClusterBinBoundariesMetres,
  'kMinZoom': kMinZoom,
  'kMaxZoom': kMaxZoom,
  'kMarkerAppearanceFadeMs': kMarkerAppearanceFadeDuration.inMilliseconds,
  'kMarkerCardCullMarginPx': kMarkerCardCullMarginPx,
  'kMarkerDotCullMarginPx': kMarkerDotCullMarginPx,
  'kPreviewImageCacheCap': kPreviewImageCacheCap,
  'kThumbnailRetryAfterMs': kDefaultThumbnailRetryAfter.inMilliseconds,
  'kParitySampleIntervalMs': kParitySampleInterval.inMilliseconds,
  'kParitySampleMarkers': kParitySampleMarkers,
  'kBaselineZoom': kBaselineZoom,
  'kSettlePauseMs': kSettlePause.inMilliseconds,
};
