/// Interactive playground for the vector patina spike
/// (`integration_test/patina_vector_spike_test.dart`, `support/vector_spike_*.dart`):
/// a plain `runApp` entrypoint, not a test, that mounts a free-camera map on
/// the app's real MapTiler style so the pipeline can be exercised by hand —
/// pan/zoom/pitch to any view, then run Build/Recolour and read the
/// `[PATINA-SPIKE]` span lines this prints to the `flutter run` terminal.
///
/// Bare `MaplibreMap`, not `MapScreen`: the spike arms only need a
/// controller and a settled view, and pulling in `MapScreen` would drag in
/// auth, posts, and clustering just to get one. Same reasoning excuses this
/// from `patinaOverlayEnabledProvider`/`ProviderScope` — there is no bitmap
/// pipeline running alongside it to disable.
///
/// Throwaway: no assertions, nothing here lands in `lib/`.
library;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/features/map/patina_style_palette.dart';
import 'package:geo_social/features/map/patina_tiles.dart';

import 'support/vector_spike_cells.dart';
import 'support/vector_spike_geometry.dart';
import 'support/vector_spike_pipeline.dart';

const _london = LatLng(51.5074, -0.1278);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await dotenv.load(fileName: '.env');
  runApp(const _PlaygroundApp());
}

class _PlaygroundApp extends StatelessWidget {
  const _PlaygroundApp();

  @override
  Widget build(BuildContext context) =>
      const MaterialApp(home: _PlaygroundScreen());
}

class _PlaygroundScreen extends StatefulWidget {
  const _PlaygroundScreen();

  @override
  State<_PlaygroundScreen> createState() => _PlaygroundScreenState();
}

class _PlaygroundScreenState extends State<_PlaygroundScreen> {
  MapLibreMapController? _controller;
  bool _styleLoaded = false;
  bool _busy = false;
  bool _hasBuild = false;
  int? _lastTotalMs;

  // One fetcher for the process lifetime — its LRU tile cache is worth
  // keeping warm across repeated Build presses over overlapping views.
  final _fetcher = PatinaTileFetcher();

  // Style palette is a one-shot session fetch (matches
  // patinaStylePaletteProvider's own contract), cached after the first
  // Build rather than refetched every press.
  Map<String, Color>? _originals;
  double? _referenceHueDeg;
  Map<String, double>? _roadWidths;

  // The last build's cells/geometry — what Recolour replays against.
  List<SpikeCell>? _cells;
  SpikeClippedGeometry? _geometry;
  Map<String, Float64List>? _backgroundRings;

  double _surroundRadiusM = 2000;

  void _onSurroundRadiusChanged(double value) =>
      setState(() => _surroundRadiusM = value);

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        MapLibreMap(
          styleString: patinaStyleUrl(apiKey: dotenv.env['MAPTILER_API_KEY']!),
          minMaxZoomPreference: const MinMaxZoomPreference(kMinZoom, kMaxZoom),
          initialCameraPosition: const CameraPosition(
            target: _london,
            zoom: kInitialZoom,
          ),
          myLocationEnabled: false,
          trackCameraPosition: true,
          onMapCreated: (controller) =>
              setState(() => _controller = controller),
          onStyleLoadedCallback: () => setState(() => _styleLoaded = true),
        ),
        Positioned(
          left: 12,
          right: 12,
          top: 12,
          // right is pinned too so the panel's width is bounded — otherwise
          // the button Wrap below never finds a width to wrap against and
          // renders every button on one row past the screen edge.
          child: SafeArea(child: _DebugPanel(state: this)),
        ),
      ],
    ),
  );

  bool get _canBuild => _controller != null && _styleLoaded && !_busy;
  bool get _canRecolour => _hasBuild && !_busy;

  Future<void> _onBuildPressed() async {
    final controller = _controller;
    if (controller == null || _busy) return;
    final viewportSize = MediaQuery.of(context).size;
    final devicePixelRatio = MediaQuery.of(context).devicePixelRatio;
    setState(() => _busy = true);
    final totalWatch = Stopwatch()..start();
    try {
      final apiKey = dotenv.env['MAPTILER_API_KEY']!;
      _originals ??= await fetchStylePalette(
        dio: Dio(),
        styleUrl: patinaStyleUrl(apiKey: apiKey),
      );
      _referenceHueDeg ??= srgbToOklch(_originals!['background']!).h;
      _roadWidths ??= roadWidthPxByClass();

      final region = await controller.getVisibleRegion();
      final pairs = await capturePatinaCornerPairs(
        controller,
        region,
        viewportSize,
        devicePixelRatio,
        platform: defaultTargetPlatform,
      );
      final fit = GroundToScreen.fromPairs(pairs);
      if (fit == null) {
        debugPrint(
          '[PATINA-SPIKE] build aborted: degenerate corner fit for current view.',
        );
        return;
      }
      final quad = cornerPairsToQuad(pairs);
      final cells = synthesizeCrustedCells(quad);
      debugPrint('[PATINA-SPIKE] cells=${cells.length} quad synthesised');

      final backgroundRings = {
        for (final cell in cells) cell.cellId: cellBoundaryFlat(cell),
      };
      final tiles = zoomTilesForQuad(quad, fit, kSpikeDataTileZoom);

      final fetchWatch = Stopwatch()..start();
      final bytesList = await Future.wait([
        for (final t in tiles)
          _fetcher.tileBytes(kSpikeDataTileZoom, t.x, t.y, apiKey: apiKey),
      ]);
      fetchWatch.stop();

      final clipInput = SpikeClipInput(
        tiles: [
          for (var i = 0; i < tiles.length; i++)
            SpikeTileBytes(x: tiles[i].x, y: tiles[i].y, bytes: bytesList[i]),
        ],
        tileZoom: kSpikeDataTileZoom,
        cellBoundaries: backgroundRings,
      );
      final geometry = await computeClippedGeometryIsolated(clipInput);

      final colourInput = SpikeColourInput(
        clipped: geometry,
        cellPatinaById: {for (final c in cells) c.cellId: c.patina},
        cellBackgroundRingById: backgroundRings,
        originals: _originals!,
        referenceHueDeg: _referenceHueDeg!,
        roadWidthPxByClass: _roadWidths!,
      );
      final colour = await colourAndAssembleIsolated(colourInput);

      if (_hasBuild) await _teardownPublished(controller);
      final channelMs = await publishSpikeSourcesInitial(
        controller,
        groundFc: colour.groundFc,
        buildingFc: colour.buildingFc,
        roadFc: colour.roadFc,
      );

      totalWatch.stop();
      printSpikeSpan(
        arm: 'build',
        fetchMs: fetchWatch.elapsedMilliseconds,
        decodeMs: geometry.decodeMs,
        clipMs: geometry.clipMs,
        colourMs: colour.colourMs,
        jsonMs: colour.jsonMs,
        channelMs: channelMs,
        cells: cells.length,
        features: colour.featureCount,
        bytes: colour.totalBytes,
        over16ms: 0,
        over32ms: 0,
      );

      _cells = cells;
      _geometry = geometry;
      _backgroundRings = backgroundRings;
      _hasBuild = true;
      setState(() => _lastTotalMs = totalWatch.elapsedMilliseconds);
    } catch (e, st) {
      debugPrint('[PATINA-SPIKE] build failed: $e\n$st');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onRecolourPressed() async {
    final controller = _controller;
    if (controller == null || _busy || !_hasBuild) return;
    setState(() => _busy = true);
    final totalWatch = Stopwatch()..start();
    try {
      final shifted = randomisedStrengths(_cells!);
      final colourInput = SpikeColourInput(
        clipped: _geometry!,
        cellPatinaById: {for (final c in shifted) c.cellId: c.patina},
        cellBackgroundRingById: _backgroundRings!,
        originals: _originals!,
        referenceHueDeg: _referenceHueDeg!,
        roadWidthPxByClass: _roadWidths!,
      );
      final recoloured = await colourAndAssembleIsolated(colourInput);
      final channelMs = await republishSpikeSources(
        controller,
        groundFc: recoloured.groundFc,
        buildingFc: recoloured.buildingFc,
        roadFc: recoloured.roadFc,
      );

      totalWatch.stop();
      printSpikeSpan(
        arm: 'recolour',
        fetchMs: 0,
        decodeMs: 0,
        clipMs: 0,
        colourMs: recoloured.colourMs,
        jsonMs: recoloured.jsonMs,
        channelMs: channelMs,
        cells: _cells!.length,
        features: recoloured.featureCount,
        bytes: recoloured.totalBytes,
        over16ms: 0,
        over32ms: 0,
      );
      setState(() => _lastTotalMs = totalWatch.elapsedMilliseconds);
    } catch (e, st) {
      debugPrint('[PATINA-SPIKE] recolour failed: $e\n$st');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The decisive experiment: recolours without resending any geometry.
  /// Same fresh random strengths as [_onRecolourPressed], but resolved into
  /// a nested match expression and applied through [applySpikePaintExpressions]
  /// instead of a `setGeoJsonSource` republish.
  Future<void> _onRecolourPaintPressed() async {
    final controller = _controller;
    if (controller == null || _busy || !_hasBuild) return;
    setState(() => _busy = true);
    final totalWatch = Stopwatch()..start();
    try {
      final shifted = randomisedStrengths(_cells!);
      final colourInput = SpikeColourInput(
        clipped: _geometry!,
        cellPatinaById: {for (final c in shifted) c.cellId: c.patina},
        cellBackgroundRingById: _backgroundRings!,
        originals: _originals!,
        referenceHueDeg: _referenceHueDeg!,
        roadWidthPxByClass: _roadWidths!,
      );
      final expressions = await buildPaintExpressionsIsolated(colourInput);
      final channelMs = await applySpikePaintExpressions(
        controller,
        expressions,
      );

      totalWatch.stop();
      printSpikePaintSpan(
        arm: 'recolour-paint',
        colourMs: expressions.colourMs,
        exprBytes: expressions.exprBytes,
        channelMs: channelMs,
        cells: _cells!.length,
        features: countClippedFeatures(_geometry!),
      );
      setState(() => _lastTotalMs = totalWatch.elapsedMilliseconds);
    } catch (e, st) {
      debugPrint('[PATINA-SPIKE] recolour-paint failed: $e\n$st');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Every res-9 cell whose boundary intersects the disc of
  /// [_surroundRadiusM] around the current camera target — the full
  /// potential far-cell zone at once, independent of the settled view quad
  /// [_onBuildPressed] uses. Runs the whole fetch/decode/clip/colour/publish
  /// pipeline and reports process RSS right after publish, since that's the
  /// "how much does holding it all cost" question a worst-case radius asks.
  Future<void> _onSurroundPressed() async {
    final controller = _controller;
    if (controller == null || _busy) return;
    setState(() => _busy = true);
    final totalWatch = Stopwatch()..start();
    try {
      final apiKey = dotenv.env['MAPTILER_API_KEY']!;
      _originals ??= await fetchStylePalette(
        dio: Dio(),
        styleUrl: patinaStyleUrl(apiKey: apiKey),
      );
      _referenceHueDeg ??= srgbToOklch(_originals!['background']!).h;
      _roadWidths ??= roadWidthPxByClass();

      final target =
          controller.cameraPosition?.target ??
          await _fallbackCameraTarget(controller);
      final cells = synthesizeSurroundCells(
        targetLat: target.latitude,
        targetLng: target.longitude,
        radiusMetres: _surroundRadiusM,
      );
      debugPrint(
        '[PATINA-SPIKE] surround cells=${cells.length} radius=${_surroundRadiusM.round()}m',
      );

      final backgroundRings = {
        for (final cell in cells) cell.cellId: cellBoundaryFlat(cell),
      };

      // The disc's own bbox undershoots cells whose boundary only pokes past
      // its edge, so the tile cover is sized off every kept cell's actual
      // boundary instead.
      final bbox = bboxOfPoints([for (final c in cells) ...c.boundary]);
      final minLng = bbox.minX * 360 - 180;
      final maxLng = bbox.maxX * 360 - 180;
      final maxLat = latDegFromMercatorYFraction(bbox.minY);
      final minLat = latDegFromMercatorYFraction(bbox.maxY);
      final tiles = tilesForBox(
        minLat: minLat,
        maxLat: maxLat,
        minLng: minLng,
        maxLng: maxLng,
        tileZoom: kSpikeDataTileZoom,
      );

      final fetchWatch = Stopwatch()..start();
      final bytesList = <Uint8List>[];
      const batchSize = 16;
      for (var i = 0; i < tiles.length; i += batchSize) {
        final end = i + batchSize > tiles.length ? tiles.length : i + batchSize;
        final batch = tiles.sublist(i, end);
        final batchBytes = await Future.wait([
          for (final t in batch)
            _fetcher.tileBytes(kSpikeDataTileZoom, t.x, t.y, apiKey: apiKey),
        ]);
        bytesList.addAll(batchBytes);
        debugPrint(
          '[PATINA-SPIKE] surround fetch progress: ${bytesList.length}/${tiles.length} tiles',
        );
      }
      fetchWatch.stop();

      final clipInput = SpikeClipInput(
        tiles: [
          for (var i = 0; i < tiles.length; i++)
            SpikeTileBytes(x: tiles[i].x, y: tiles[i].y, bytes: bytesList[i]),
        ],
        tileZoom: kSpikeDataTileZoom,
        cellBoundaries: backgroundRings,
      );
      final geometry = await computeClippedGeometryIsolated(clipInput);

      final colourInput = SpikeColourInput(
        clipped: geometry,
        cellPatinaById: {for (final c in cells) c.cellId: c.patina},
        cellBackgroundRingById: backgroundRings,
        originals: _originals!,
        referenceHueDeg: _referenceHueDeg!,
        roadWidthPxByClass: _roadWidths!,
      );
      final colour = await colourAndAssembleIsolated(colourInput);

      if (_hasBuild) await _teardownPublished(controller);
      final channelMs = await publishSpikeSourcesInitial(
        controller,
        groundFc: colour.groundFc,
        buildingFc: colour.buildingFc,
        roadFc: colour.roadFc,
      );

      debugPrint('[PATINA-SPIKE] arm=surround rss=${currentRssMb()}MB');

      totalWatch.stop();
      printSpikeSpan(
        arm: 'surround',
        fetchMs: fetchWatch.elapsedMilliseconds,
        decodeMs: geometry.decodeMs,
        clipMs: geometry.clipMs,
        colourMs: colour.colourMs,
        jsonMs: colour.jsonMs,
        channelMs: channelMs,
        cells: cells.length,
        features: colour.featureCount,
        bytes: colour.totalBytes,
        over16ms: 0,
        over32ms: 0,
      );

      _cells = cells;
      _geometry = geometry;
      _backgroundRings = backgroundRings;
      _hasBuild = true;
      setState(() => _lastTotalMs = totalWatch.elapsedMilliseconds);
    } catch (e, st) {
      debugPrint('[PATINA-SPIKE] surround failed: $e\n$st');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// [MapLibreMapController.cameraPosition]'s fallback when
  /// `trackCameraPosition` hasn't delivered a camera event yet — the visible
  /// region's own centre, same technique [_fallbackCornerPairs] uses for its
  /// corners.
  Future<LatLng> _fallbackCameraTarget(MapLibreMapController controller) async {
    final region = await controller.getVisibleRegion();
    return LatLng(
      (region.southwest.latitude + region.northeast.latitude) / 2,
      (region.southwest.longitude + region.northeast.longitude) / 2,
    );
  }

  /// Clears a prior Build's sources/layers before a fresh one republishes —
  /// `publishSpikeSourcesInitial` errors on an id that already exists, and a
  /// second Build over a new view needs new geometry, not `setGeoJsonSource`.
  Future<void> _teardownPublished(MapLibreMapController controller) async {
    for (final id in [
      kSpikeGroundLayer,
      kSpikeBuildingLayer,
      kSpikeRoadLayer,
    ]) {
      try {
        await controller.removeLayer(id);
      } catch (_) {
        // Nothing published under this id yet.
      }
    }
    for (final id in [
      kSpikeGroundSource,
      kSpikeBuildingSource,
      kSpikeRoadSource,
    ]) {
      try {
        await controller.removeSource(id);
      } catch (_) {
        // Nothing published under this id yet.
      }
    }
  }
}

class _DebugPanel extends StatelessWidget {
  const _DebugPanel({required this.state});

  final _PlaygroundScreenState state;

  // The default IconButton disabled colour comes from the ambient theme
  // (unset here, so Material's light-theme default: near-black), invisible
  // against this panel's own black87 background unless overridden per-state.
  static final _iconButtonStyle = IconButton.styleFrom(
    foregroundColor: Colors.white,
    disabledForegroundColor: Colors.white38,
  );

  @override
  Widget build(BuildContext context) => Material(
    elevation: 4,
    borderRadius: BorderRadius.circular(8),
    color: Colors.black87,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 240),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                IconButton(
                  tooltip: 'Build',
                  style: _iconButtonStyle,
                  onPressed: state._canBuild ? state._onBuildPressed : null,
                  icon: const Icon(Icons.construction),
                ),
                IconButton(
                  tooltip: 'Recolour (republish)',
                  style: _iconButtonStyle,
                  onPressed: state._canRecolour
                      ? state._onRecolourPressed
                      : null,
                  icon: const Icon(Icons.palette),
                ),
                IconButton(
                  tooltip: 'Recolour (paint)',
                  style: _iconButtonStyle,
                  onPressed: state._canRecolour
                      ? state._onRecolourPaintPressed
                      : null,
                  icon: const Icon(Icons.format_paint),
                ),
                IconButton(
                  tooltip: 'Surround',
                  style: _iconButtonStyle,
                  onPressed: state._canBuild ? state._onSurroundPressed : null,
                  icon: const Icon(Icons.radar),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: Slider(
                    value: state._surroundRadiusM,
                    min: 1000,
                    max: 5000,
                    divisions: 8,
                    onChanged: state._busy
                        ? null
                        : state._onSurroundRadiusChanged,
                  ),
                ),
                Text(
                  '${state._surroundRadiusM.round()}m',
                  style: const TextStyle(color: Colors.white),
                ),
              ],
            ),
            if (state._busy)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: SizedBox(
                  height: 16,
                  width: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                ),
              ),
            if (state._lastTotalMs != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'last total: ${state._lastTotalMs}ms',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
