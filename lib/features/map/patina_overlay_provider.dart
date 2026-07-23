/// The settle-driven patina pipeline: on a camera settle or a far-cell
/// change, fetches this viewport's basemap tiles, composes a
/// [PatinaScene] off the UI isolate (`Isolate.run`), paints and PNG-encodes
/// it on the UI isolate, and publishes a [PatinaOverlayFrame] for
/// `map_screen` to register as a MapLibre image source.
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_compose.dart';
import 'package:geo_social/core/engines/patina_render/patina_paint.dart';
import 'package:geo_social/core/engines/patina_render/patina_palette.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import './map_fetch_provider.dart';
import './patina_tiles.dart';

/// Toggles the whole pipeline. `false` clears any published frame — see
/// [PatinaOverlayNotifier.build].
class PatinaOverlayEnabledNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

final patinaOverlayEnabledProvider =
    NotifierProvider<PatinaOverlayEnabledNotifier, bool>(
      PatinaOverlayEnabledNotifier.new,
      name: 'patinaOverlayEnabled',
    );

/// The single [PatinaTileFetcher] (and so its LRU tile cache) shared across
/// every compose pass for the lifetime of the container.
final patinaTileFetcherProvider = Provider<PatinaTileFetcher>(
  (ref) => PatinaTileFetcher(),
  name: 'patinaTileFetcher',
);

/// One composed bitmap, ready for `addImageSource`/`updateImageSource`.
class PatinaOverlayFrame {
  const PatinaOverlayFrame({required this.pngBytes, required this.quad});

  final Uint8List pngBytes;
  final LatLngQuad quad;
}

/// Quad viewport factor default — how much of the assumed viewport the
/// fetched box spans, matching the repaint spike's calibrated assumption.
const double kDefaultPatinaViewportFactor = 1.5;

/// Assumed on-screen viewport height/width in px the quad sizes against —
/// a fixed assumption rather than the device's real viewport, mirroring
/// the repaint spike (see `patina_repaint_spike.dart`).
const double kDefaultPatinaViewportAssumptionPx = 1200.0;

/// Compositor bitmap side length in px, matching the repaint spike's proven
/// size.
const double kDefaultPatinaBitmapSizePx = 2048.0;

/// Fixed MVT fetch zoom — MapTiler's planet tileset, not the camera's zoom.
const int kDefaultPatinaTileZoom = 14;

String _defaultApiKeyGetter() => dotenv.env['MAPTILER_API_KEY']!;

/// Drives [PatinaOverlayFrame] production. Every tunable is constructor-
/// settable with a production default so retuning breaks zero tests.
class PatinaOverlayNotifier extends Notifier<PatinaOverlayFrame?> {
  PatinaOverlayNotifier({
    this.viewportFactor = kDefaultPatinaViewportFactor,
    this.viewportAssumptionPx = kDefaultPatinaViewportAssumptionPx,
    this.bitmapSizePx = kDefaultPatinaBitmapSizePx,
    this.tileZoom = kDefaultPatinaTileZoom,
    this.palette = const PatinaPalette(),
    this.roadWidths = const RoadWidthTable(),
    String Function()? apiKeyGetter,
  }) : apiKeyGetter = apiKeyGetter ?? _defaultApiKeyGetter;

  final double viewportFactor;
  final double viewportAssumptionPx;
  final double bitmapSizePx;
  final int tileZoom;
  final PatinaPalette palette;
  final RoadWidthTable roadWidths;
  final String Function() apiKeyGetter;

  CameraPosition? _lastPose;
  List<FarCell>? _lastFar;
  PatinaOverlayFrame? _lastFrame;

  /// Cancellation is a generation counter, not a token: a newer trigger
  /// bumps this, and a stale run notices at its next checkpoint and drops
  /// its result silently rather than publishing over a fresher one.
  int _generation = 0;

  int _inFlight = 0;
  Completer<void>? _idle;
  bool _disposed = false;

  @override
  PatinaOverlayFrame? build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);

    final enabled = ref.watch(patinaOverlayEnabledProvider);
    final far = ref.watch(mapDataProvider.select((s) => s.far));

    if (!enabled) {
      _generation++; // invalidates any run left over from before disabling
      // _lastPose deliberately survives: map_screen forwards settles even
      // while disabled, so enabling composes immediately from the remembered
      // pose instead of waiting for the user to move the camera again.
      _lastFar = null;
      _lastFrame = null;
      return null;
    }

    if (!identical(far, _lastFar)) {
      _lastFar = far;
      final pose = _lastPose;
      if (pose != null) unawaited(_runCompose(pose, far));
    }

    return _lastFrame;
  }

  /// The settle entry `map_screen` calls once the camera comes to rest.
  /// No-ops while disabled.
  void onCameraIdle(CameraPosition pose) {
    _lastPose = pose;
    if (!ref.read(patinaOverlayEnabledProvider)) return;
    unawaited(_runCompose(pose, ref.read(mapDataProvider).far));
  }

  /// Completes once no compose pass is in flight — lets a test await a
  /// definitive settle instead of a fixed delay.
  Future<void> whenIdle() {
    if (_inFlight == 0) return Future.value();
    return (_idle ??= Completer<void>()).future;
  }

  Future<void> _runCompose(CameraPosition pose, List<FarCell> cells) async {
    final myGeneration = ++_generation;
    _inFlight++;
    try {
      final quad = _quadForPose(
        pose,
        viewportFactor: viewportFactor,
        viewportAssumptionPx: viewportAssumptionPx,
      );
      final box = MercatorBox.forLatLngBox(
        minLat: quad.minLat,
        maxLat: quad.maxLat,
        minLng: quad.minLng,
        maxLng: quad.maxLng,
        bitmapSizePx: bitmapSizePx,
      );
      final tiles = tilesForBox(
        minLat: quad.minLat,
        maxLat: quad.maxLat,
        minLng: quad.minLng,
        maxLng: quad.maxLng,
        tileZoom: tileZoom,
      );

      final apiKey = apiKeyGetter();
      final fetcher = ref.read(patinaTileFetcherProvider);

      final fetchWatch = Stopwatch()..start();
      final tileBytes = await Future.wait([
        for (final t in tiles)
          fetcher.tileBytes(tileZoom, t.x, t.y, apiKey: apiKey),
      ]);
      fetchWatch.stop();
      if (_generation != myGeneration) return;

      final input = PatinaComposeInput(
        tiles: [
          for (var i = 0; i < tiles.length; i++)
            PatinaComposeTile(
              bytes: tileBytes[i],
              tileX: tiles[i].x,
              tileY: tiles[i].y,
            ),
        ],
        tileZoom: tileZoom,
        cells: cells,
        box: box,
        palette: palette,
        settledZoom: pose.zoom,
        roadWidths: roadWidths,
      );

      final sceneWatch = Stopwatch()..start();
      final scene = await Isolate.run(() => composePatinaScene(input));
      sceneWatch.stop();
      if (_generation != myGeneration) return;

      final paintWatch = Stopwatch()..start();
      final picture = paintPatinaScene(scene, bitmapSizePx: bitmapSizePx);
      paintWatch.stop();

      final encodeWatch = Stopwatch()..start();
      final image = await picture.toImage(
        bitmapSizePx.toInt(),
        bitmapSizePx.toInt(),
      );
      final Uint8List pngBytes;
      try {
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        if (byteData == null) {
          throw StateError('PatinaOverlay: PNG encode returned null.');
        }
        pngBytes = byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        );
      } finally {
        image.dispose();
      }
      encodeWatch.stop();

      debugPrint(
        '[PATINA] tiles=${tiles.length} '
        'fetch=${fetchWatch.elapsedMilliseconds}ms '
        'scene=${sceneWatch.elapsedMilliseconds}ms '
        'paint=${paintWatch.elapsedMilliseconds}ms '
        'encode=${encodeWatch.elapsedMilliseconds}ms',
      );

      if (_disposed || _generation != myGeneration) return;
      final frame = PatinaOverlayFrame(
        pngBytes: pngBytes,
        quad: _toLatLngQuad(quad),
      );
      _lastFrame = frame;
      state = frame;
    } catch (e, st) {
      faultLog.report(e, st, context: 'patinaOverlay');
      debugPrint('[PATINA] frame failed: $e');
    } finally {
      _inFlight--;
      if (_inFlight == 0) {
        final idle = _idle;
        _idle = null;
        idle?.complete();
      }
    }
  }
}

final patinaOverlayProvider =
    NotifierProvider<PatinaOverlayNotifier, PatinaOverlayFrame?>(
      PatinaOverlayNotifier.new,
      name: 'patinaOverlay',
    );

typedef _PoseQuad = ({
  double minLat,
  double maxLat,
  double minLng,
  double maxLng,
});

/// An axis-aligned lat/lng box around [pose]'s target, sized to
/// [viewportFactor] times the assumed [viewportAssumptionPx] viewport —
/// the same calibration the repaint spike proved (see
/// `patina_repaint_spike.dart`).
_PoseQuad _quadForPose(
  CameraPosition pose, {
  required double viewportFactor,
  required double viewportAssumptionPx,
}) {
  final lat = pose.target.latitude;
  final lng = pose.target.longitude;

  final metresPerPixel =
      kMetresPerPixelEquatorZoom0 * cos(lat * pi / 180) / pow(2, pose.zoom);
  final halfSpanMetres =
      viewportFactor * viewportAssumptionPx / 2 * metresPerPixel;

  final dLatDeg = halfSpanMetres / kEarthRadiusMetres * 180 / pi;
  final dLngDeg =
      halfSpanMetres / (kEarthRadiusMetres * cos(lat * pi / 180)) * 180 / pi;

  return (
    minLat: lat - dLatDeg,
    maxLat: lat + dLatDeg,
    minLng: lng - dLngDeg,
    maxLng: lng + dLngDeg,
  );
}

/// Corner order fixed by the plugin's [LatLngQuad]: topLeft, topRight,
/// bottomRight, bottomLeft (clockwise from the north-west corner).
LatLngQuad _toLatLngQuad(_PoseQuad quad) => LatLngQuad(
  topLeft: LatLng(quad.maxLat, quad.minLng),
  topRight: LatLng(quad.maxLat, quad.maxLng),
  bottomRight: LatLng(quad.minLat, quad.maxLng),
  bottomLeft: LatLng(quad.minLat, quad.minLng),
);
