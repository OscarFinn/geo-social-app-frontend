import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:vector_tile/vector_tile.dart' show VectorTileGeomType;

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/cell_bounds.dart';
import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart';
import 'package:geo_social/core/engines/patina_render/cell_geometry_cache.dart';
import 'package:geo_social/core/engines/patina_render/cell_scheduler.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/engines/patina_render/shard_geojson.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/observability/fault.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import 'package:geo_social/core/observability/fault_sink.dart';
import 'package:geo_social/core/observability/memory_probe.dart';
import 'package:geo_social/core/observability/memory_probe_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/patina_overlay_provider.dart'
    show patinaTileFetcherProvider;
import 'package:geo_social/features/map/patina_style_palette.dart';
import 'package:geo_social/features/map/patina_tiles.dart';
import 'package:geo_social/features/map/patina_vector_overlay_provider.dart';

import '../../support/mvt_fixtures.dart';

/// Skips all GPS/network wiring — state is driven by [setFar] instead
/// (mirrors `patina_overlay_provider_test.dart`'s own `FakeMapNotifier`).
class FakeMapNotifier extends MapNotifier {
  FakeMapNotifier({this.initialFar = const []});
  final List<FarCell> initialFar;
  @override
  MapState build() => MapState.initial().copyWith(far: initialFar);
  void setFar(List<FarCell> far) => state = state.copyWith(far: far);
}

/// Returns an empty tile immediately — enough to drive shard builds end to
/// end without a real network call, when the test doesn't care about the
/// built geometry's own content.
class _ImmediateFetcher extends PatinaTileFetcher {
  int callCount = 0;
  @override
  Future<Uint8List> tileBytes(
    int z,
    int x,
    int y, {
    required String apiKey,
  }) async {
    callCount++;
    return buildMvtBytes(const []);
  }
}

/// Always returns [bytes], counting calls — for the one test that cares
/// what the fetched tile actually contains.
class _FixedFetcher extends PatinaTileFetcher {
  _FixedFetcher(this.bytes);
  final Uint8List bytes;
  int callCount = 0;
  @override
  Future<Uint8List> tileBytes(
    int z,
    int x,
    int y, {
    required String apiKey,
  }) async {
    callCount++;
    return bytes;
  }
}

/// Always fails — reproduces a build that can never complete its fetch.
class _ThrowingFetcher extends PatinaTileFetcher {
  @override
  Future<Uint8List> tileBytes(
    int z,
    int x,
    int y, {
    required String apiKey,
  }) async {
    throw Exception('network failure');
  }
}

/// Records every call and blocks each on its own [Completer] until the test
/// releases it — lets a test hold a build in flight deterministically.
class _RecordingGatedFetcher extends PatinaTileFetcher {
  final List<({int z, int x, int y})> calls = [];
  final List<Completer<void>> gates = [];
  @override
  Future<Uint8List> tileBytes(
    int z,
    int x,
    int y, {
    required String apiKey,
  }) async {
    calls.add((z: z, x: x, y: y));
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    return buildMvtBytes(const []);
  }
}

/// Records every shard lifecycle callback on top of the real [CellScheduler]
/// logic (`super...`) — the test-side proxy for the registry query
/// [CellScheduler] itself exposes no way to ask for directly.
class _RecordingScheduler extends CellScheduler {
  final List<int> builtShardIds = [];
  final List<int> failedShardIds = [];

  @override
  void onShardBuilt(int shardId) {
    builtShardIds.add(shardId);
    super.onShardBuilt(shardId);
  }

  @override
  void onShardBuildFailed(int shardId) {
    failedShardIds.add(shardId);
    super.onShardBuildFailed(shardId);
  }
}

class _RecordingFaultSink implements FaultSink {
  final List<Fault> faults = [];
  @override
  void receive(Fault fault) => faults.add(fault);
}

/// A small square boundary around ([lat], [lng]) — real enough to clip
/// against, sized well below the corner-pair spans this file's tests use.
Float64List _squareBoundary(double lat, double lng, double size) =>
    Float64List.fromList([
      lat + size,
      lng - size,
      lat + size,
      lng + size,
      lat - size,
      lng + size,
      lat - size,
      lng - size,
    ]);

FarCell _simpleCell(
  String id, {
  double lat = 0,
  double lng = 0,
  int patina = 200,
  double size = 0.001,
}) => FarCell(
  cellId: id,
  pulse: 0,
  patina: patina,
  friendIds: const [],
  lat: lat,
  lng: lng,
  boundary: _squareBoundary(lat, lng, size),
);

CameraPosition _poseAt(double lat, double lng) =>
    CameraPosition(target: LatLng(lat, lng), zoom: 10);

/// An axis-aligned corner-pair quad centred on ([lat], [lng]) — the
/// fallback-style TL/TR/BL/BR convention `onSettle` expects (matches
/// `patina_overlay_provider_test.dart`'s own `_cornerPairsFor`).
List<CornerPair> _localCornerPairs({
  required double lat,
  required double lng,
  double halfSpanDeg = 0.05,
  double screenW = 400,
  double screenH = 800,
}) {
  final minLat = lat - halfSpanDeg;
  final maxLat = lat + halfSpanDeg;
  final minLng = lng - halfSpanDeg;
  final maxLng = lng + halfSpanDeg;
  return [
    (
      ground: (mx: mercatorXFraction(minLng), my: mercatorYFraction(maxLat)),
      screen: (sx: 0.0, sy: 0.0),
    ),
    (
      ground: (mx: mercatorXFraction(maxLng), my: mercatorYFraction(maxLat)),
      screen: (sx: screenW, sy: 0.0),
    ),
    (
      ground: (mx: mercatorXFraction(minLng), my: mercatorYFraction(minLat)),
      screen: (sx: 0.0, sy: screenH),
    ),
    (
      ground: (mx: mercatorXFraction(maxLng), my: mercatorYFraction(minLat)),
      screen: (sx: screenW, sy: screenH),
    ),
  ];
}

/// One data tile's grid coordinate, real enough for `tilesForCellBoundary`
/// to resolve to it and nothing else — a zoom4 tile is wide (~22.5deg), so
/// the fixture cell below sizes itself as a fraction of it rather than
/// assuming any fixed metres/degrees relationship.
const _fixtureTileZoom = 4;
const _fixtureTileX = 8;
const _fixtureTileY = 8;

/// A cell plus real MVT bytes containing one feature per stratum (building
/// polygon, primary road line, grass ground polygon, river waterway line),
/// every point forward-computed from the fixture tile's own bounds so it
/// lands exactly inside the cell regardless of the tile's real-world size —
/// the one test needing genuine, non-empty geometry through the whole
/// clip/pack/assemble pipeline.
({FarCell cell, Uint8List mvtBytes}) _richShardFixture(String cellId) {
  final bounds = tileLatLngBounds(
    zoom: _fixtureTileZoom,
    x: _fixtureTileX,
    y: _fixtureTileY,
  );
  final cellLat = (bounds.minLat + bounds.maxLat) / 2;
  final cellLng = (bounds.minLng + bounds.maxLng) / 2;
  final latSpan = (bounds.maxLat - bounds.minLat) * 0.3;
  final lngSpan = (bounds.maxLng - bounds.minLng) * 0.3;
  final innerLat = latSpan * 0.3;
  final innerLng = lngSpan * 0.3;

  final boundary = Float64List.fromList([
    cellLat + latSpan,
    cellLng - lngSpan,
    cellLat + latSpan,
    cellLng + lngSpan,
    cellLat - latSpan,
    cellLng + lngSpan,
    cellLat - latSpan,
    cellLng - lngSpan,
  ]);

  int localX(double lng) =>
      ((mercatorXFraction(lng) * (1 << _fixtureTileZoom) - _fixtureTileX) *
              4096)
          .round();
  int localY(double lat) =>
      ((mercatorYFraction(lat) * (1 << _fixtureTileZoom) - _fixtureTileY) *
              4096)
          .round();

  final square = [
    [localX(cellLng - innerLng), localY(cellLat + innerLat)],
    [localX(cellLng + innerLng), localY(cellLat + innerLat)],
    [localX(cellLng + innerLng), localY(cellLat - innerLat)],
    [localX(cellLng - innerLng), localY(cellLat - innerLat)],
  ];
  final roadLine = [
    [localX(cellLng - innerLng), localY(cellLat)],
    [localX(cellLng + innerLng), localY(cellLat)],
  ];
  final riverLine = [
    [localX(cellLng), localY(cellLat - innerLat)],
    [localX(cellLng), localY(cellLat + innerLat)],
  ];

  final mvtBytes = buildMvtBytes([
    MvtLayerSpec(
      name: 'building',
      features: [
        MvtFeatureSpec(type: VectorTileGeomType.POLYGON, points: square),
      ],
    ),
    MvtLayerSpec(
      name: 'transportation',
      features: [
        MvtFeatureSpec(
          type: VectorTileGeomType.LINESTRING,
          points: roadLine,
          properties: const {'class': 'primary'},
        ),
      ],
    ),
    MvtLayerSpec(
      name: 'landcover',
      features: [
        MvtFeatureSpec(
          type: VectorTileGeomType.POLYGON,
          points: square,
          properties: const {'class': 'grass'},
        ),
      ],
    ),
    MvtLayerSpec(
      name: 'waterway',
      features: [
        MvtFeatureSpec(type: VectorTileGeomType.LINESTRING, points: riverLine),
      ],
    ),
  ]);

  final cell = FarCell(
    cellId: cellId,
    pulse: 0,
    patina: 200,
    friendIds: const [],
    lat: cellLat,
    lng: cellLng,
    boundary: boundary,
  );

  return (cell: cell, mvtBytes: mvtBytes);
}

/// Every outer-match arm label in a `patina_layer_style.dart` colour
/// expression — `["match", ["id"], label1, value1, ..., fallback]`.
List<String> _outerArmLabels(List<Object> expr) => [
  for (var i = 2; i < expr.length - 1; i += 2) expr[i] as String,
];

/// Polls [condition] until it's true, rather than a fixed delay — mirrors
/// `patina_overlay_provider_test.dart`'s own helper.
Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not met within 5s');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

ProviderContainer _setup({
  required FakeMapNotifier points,
  required PatinaTileFetcher fetcher,
  PatinaVectorOverlayNotifier Function()? notifierFactory,
}) {
  final container = ProviderContainer(
    overrides: [
      mapDataProvider.overrideWith(() => points),
      patinaTileFetcherProvider.overrideWithValue(fetcher),
      if (notifierFactory != null)
        patinaVectorOverlayProvider.overrideWith(notifierFactory),
      patinaStylePaletteProvider.overrideWith((ref) => kDefaultBaseColors),
      patinaStyleLineWidthsProvider.overrideWith(
        (ref) => const <String, Object>{},
      ),
    ],
  );
  addTearDown(container.dispose);
  container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
  container.listen(patinaVectorOverlayProvider, (_, _) {});
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a visible cell publishes a shard with all four collections and a '
      'paint bundle carrying road width', () async {
    final fixture = _richShardFixture('cellA');
    final fetcher = _FixedFetcher(fixture.mvtBytes);
    final container = _setup(
      points: FakeMapNotifier(initialFar: [fixture.cell]),
      fetcher: fetcher,
      notifierFactory: () => PatinaVectorOverlayNotifier(
        tileZoom: _fixtureTileZoom,
        apiKeyGetter: () => 'test-key',
      ),
    );
    final notifier = container.read(patinaVectorOverlayProvider.notifier);

    notifier.onCameraIdle(
      _poseAt(fixture.cell.lat, fixture.cell.lng),
      _localCornerPairs(
        lat: fixture.cell.lat,
        lng: fixture.cell.lng,
        halfSpanDeg: 20,
      ),
      userLocation: (lat: fixture.cell.lat, lng: fixture.cell.lng),
    );
    await notifier.whenIdle();

    expect(fetcher.callCount, 1);
    final published = container.read(patinaVectorOverlayProvider);
    expect(published, hasLength(1));
    final frame = published.values.single;
    expect(frame.shardId, published.keys.single);
    expect(frame.paintVersion, 0);

    expect(frame.members, hasLength(1));
    expect(frame.members.single.$1, fixture.cell.cellId);
    final geojson = assembleShardGeoJson(frame.members);
    expect(geojson['type'], 'FeatureCollection');
    final features = (geojson['features'] as List).cast<Map<String, Object?>>();
    int classIdOf(Map<String, Object?> f) =>
        (f['properties'] as Map)['class'] as int;
    final presentClassIds = features.map(classIdOf).toSet();
    // One feature of each stratum is present: ground (grass), road
    // (primary), building, waterway (river) — the fixture's own rich mix.
    expect(presentClassIds, contains(kClassGeometryIds['grass']));
    expect(presentClassIds, contains(kClassGeometryIds['primary']));
    expect(presentClassIds, contains(kClassGeometryIds['building']));
    expect(presentClassIds, contains(kClassGeometryIds['river']));

    expect(frame.paint.roadLine.lineWidth, isA<List>());
  });

  test('a cache hit skips the fetch entirely', () async {
    final fixture = _richShardFixture('cellA');
    final fetcher = _FixedFetcher(fixture.mvtBytes);
    final cache = CellGeometryCache();
    // Builds the geometry directly, off the pure builder, with no fetch
    // involved — so the notifier's own build finds a cache hit.
    final preBuilt = buildCellGeometry(
      cellBoundary: cellBoundaryToMercator(fixture.cell.boundary),
      tileZoom: _fixtureTileZoom,
      tiles: const [],
    );
    cache.put(
      fixture.cell.cellId,
      preBuilt,
      tileVersion: kPatinaVectorCellTileVersion,
    );

    final container = _setup(
      points: FakeMapNotifier(initialFar: [fixture.cell]),
      fetcher: fetcher,
      notifierFactory: () => PatinaVectorOverlayNotifier(
        tileZoom: _fixtureTileZoom,
        apiKeyGetter: () => 'test-key',
        cache: cache,
      ),
    );
    final notifier = container.read(patinaVectorOverlayProvider.notifier);

    notifier.onCameraIdle(
      _poseAt(fixture.cell.lat, fixture.cell.lng),
      _localCornerPairs(
        lat: fixture.cell.lat,
        lng: fixture.cell.lng,
        halfSpanDeg: 20,
      ),
      userLocation: (lat: fixture.cell.lat, lng: fixture.cell.lng),
    );
    await notifier.whenIdle();

    expect(fetcher.callCount, 0);
    expect(container.read(patinaVectorOverlayProvider), hasLength(1));
  });

  group('publish gate', () {
    test('a generation bump mid-build skips publish but still calls '
        'onShardBuilt', () async {
      final cell = _simpleCell('cellA');
      final fetcher = _RecordingGatedFetcher();
      final scheduler = _RecordingScheduler();
      final points = FakeMapNotifier(initialFar: [cell]);
      final container = _setup(
        points: points,
        fetcher: fetcher,
        notifierFactory: () => PatinaVectorOverlayNotifier(
          tileZoom: 0,
          apiKeyGetter: () => 'test-key',
          scheduler: scheduler,
        ),
      );
      final notifier = container.read(patinaVectorOverlayProvider.notifier);

      notifier.onCameraIdle(
        _poseAt(0, 0),
        _localCornerPairs(lat: 0, lng: 0),
        userLocation: (lat: 0, lng: 0),
      );
      await _waitUntil(() => fetcher.gates.isNotEmpty);

      // A new (identity-different) but content-equal far list: bumps
      // generation with no scheduler-visible diff, isolating this from
      // the other two skip reasons below.
      points.setFar([cell]);
      container.read(patinaVectorOverlayProvider);

      fetcher.gates[0].complete();
      await _waitUntil(() => scheduler.builtShardIds.isNotEmpty);

      expect(container.read(patinaVectorOverlayProvider), isEmpty);
      expect(scheduler.builtShardIds, [0]);
    });

    test(
      'disposal mid-build skips publish but still calls onShardBuilt',
      () async {
        final cell = _simpleCell('cellA');
        final fetcher = _RecordingGatedFetcher();
        final scheduler = _RecordingScheduler();
        final container = ProviderContainer(
          overrides: [
            mapDataProvider.overrideWith(
              () => FakeMapNotifier(initialFar: [cell]),
            ),
            patinaTileFetcherProvider.overrideWithValue(fetcher),
            patinaVectorOverlayProvider.overrideWith(
              () => PatinaVectorOverlayNotifier(
                tileZoom: 0,
                apiKeyGetter: () => 'test-key',
                scheduler: scheduler,
              ),
            ),
            patinaStylePaletteProvider.overrideWith(
              (ref) => kDefaultBaseColors,
            ),
            patinaStyleLineWidthsProvider.overrideWith(
              (ref) => const <String, Object>{},
            ),
          ],
        );
        container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
        container.listen(patinaVectorOverlayProvider, (_, _) {});

        final notifier = container.read(patinaVectorOverlayProvider.notifier);
        notifier.onCameraIdle(
          _poseAt(0, 0),
          _localCornerPairs(lat: 0, lng: 0),
          userLocation: (lat: 0, lng: 0),
        );
        await _waitUntil(() => fetcher.gates.isNotEmpty);

        container.dispose(); // deliberately no addTearDown — disposed here

        fetcher.gates[0].complete();
        await _waitUntil(() => scheduler.builtShardIds.isNotEmpty);

        // Reaching here without a thrown "modified after dispose" error is
        // itself part of the proof: the gate must stop the write.
        expect(scheduler.builtShardIds, [0]);
      },
    );

    test(
      'an eviction mid-build skips publish but still calls onShardBuilt',
      () async {
        final cell = _simpleCell('cellA');
        final fetcher = _RecordingGatedFetcher();
        final scheduler = _RecordingScheduler();
        final container = _setup(
          points: FakeMapNotifier(initialFar: [cell]),
          fetcher: fetcher,
          notifierFactory: () => PatinaVectorOverlayNotifier(
            tileZoom: 0,
            apiKeyGetter: () => 'test-key',
            scheduler: scheduler,
          ),
        );
        final notifier = container.read(patinaVectorOverlayProvider.notifier);

        notifier.onCameraIdle(
          _poseAt(0, 0),
          _localCornerPairs(lat: 0, lng: 0),
          userLocation: (lat: 0, lng: 0),
        );
        await _waitUntil(() => fetcher.gates.isNotEmpty);

        // Settle far enough away that the cell is neither visible nor
        // within band range — the dual eviction rule drops the shard while
        // it's still building.
        notifier.onCameraIdle(
          _poseAt(60, 60),
          _localCornerPairs(lat: 60, lng: 60),
          userLocation: (lat: 60, lng: 60),
        );

        fetcher.gates[0].complete();
        await _waitUntil(() => scheduler.builtShardIds.isNotEmpty);

        expect(container.read(patinaVectorOverlayProvider), isEmpty);
        expect(scheduler.builtShardIds, [0]);
      },
    );
  });

  test('recolour bumps paintVersion, reuses members identity, and omits '
      'un-crusted cells from expressions', () async {
    final cellA = _simpleCell('cellA', lat: 0, lng: 0, patina: 200);
    final cellB = _simpleCell('cellB', lat: 0.002, lng: 0.002, patina: 200);
    final fetcher = _ImmediateFetcher();
    final points = FakeMapNotifier(initialFar: [cellA, cellB]);
    final container = _setup(
      points: points,
      fetcher: fetcher,
      notifierFactory: () =>
          PatinaVectorOverlayNotifier(apiKeyGetter: () => 'test-key'),
    );
    final notifier = container.read(patinaVectorOverlayProvider.notifier);

    notifier.onCameraIdle(
      _poseAt(0, 0),
      _localCornerPairs(lat: 0, lng: 0),
      userLocation: (lat: 0, lng: 0),
    );
    await notifier.whenIdle();

    final before = container.read(patinaVectorOverlayProvider).values.single;
    expect(before.paintVersion, 0);
    final beforeLabels = _outerArmLabels(before.paint.groundFillColor);
    expect(beforeLabels, hasLength(2));

    // cellB drops out of the crusted set; cellA's strength changes.
    points.setFar([
      FarCell(
        cellId: cellA.cellId,
        pulse: 0,
        patina: 50,
        friendIds: const [],
        lat: cellA.lat,
        lng: cellA.lng,
        boundary: cellA.boundary,
      ),
    ]);
    container.read(patinaVectorOverlayProvider);
    await notifier.whenIdle();

    final after = container.read(patinaVectorOverlayProvider).values.single;
    expect(after.paintVersion, 1);
    // The shard's own member order (its geometry identity) never changes —
    // recolour reuses the published frame's own `members` list rather than
    // a second parallel record of it, so both cells still carry their
    // geometry even though cellB drops out of the crusted set.
    expect(identical(after.members, before.members), isTrue);
    expect(after.members.map((m) => m.$1).toSet(), {'cellA', 'cellB'});
    // The surviving member (cellA) keeps its original arm label — the one
    // un-crusted member (cellB) just loses its arm, not shifts anyone
    // else's.
    final afterLabels = _outerArmLabels(after.paint.groundFillColor);
    expect(afterLabels, hasLength(1));
    expect(beforeLabels, containsAll(afterLabels));
  });

  test('an evicted shard drops its published frame', () async {
    final cell = _simpleCell('cellA');
    final fetcher = _ImmediateFetcher();
    final container = _setup(
      points: FakeMapNotifier(initialFar: [cell]),
      fetcher: fetcher,
      notifierFactory: () =>
          PatinaVectorOverlayNotifier(apiKeyGetter: () => 'test-key'),
    );
    final notifier = container.read(patinaVectorOverlayProvider.notifier);

    notifier.onCameraIdle(
      _poseAt(0, 0),
      _localCornerPairs(lat: 0, lng: 0),
      userLocation: (lat: 0, lng: 0),
    );
    await notifier.whenIdle();
    expect(container.read(patinaVectorOverlayProvider), isNotEmpty);

    notifier.onCameraIdle(
      _poseAt(60, 60),
      _localCornerPairs(lat: 60, lng: 60),
      userLocation: (lat: 60, lng: 60),
    );
    await notifier.whenIdle();

    expect(container.read(patinaVectorOverlayProvider), isEmpty);
  });

  group('budget governor', () {
    test('halts band-sourced builds at the high-water mark and resumes once '
        'onMemoryPressure lifts it', () async {
      final visible = _simpleCell('visible', lat: 0, lng: 0, size: 0.001);
      // ~1.1km east: outside the visible quad below, well within the
      // default 2500m band cap of userLocation (0,0).
      final band = _simpleCell('band', lat: 0, lng: 0.01, size: 0.001);
      final fetcher = _ImmediateFetcher();
      // An empty-geometry cell still carries its own ground undercoat (the
      // cell boundary ring, 4 vertices here): 156 bytes total — 96 for the
      // three empty containers (32-byte header each) plus 60 for ground
      // (32-byte header + 16 bytes coords + 4+4+4 offset-table entries).
      // 180 puts the high-water mark (0.85 x 180 = 153) just under that.
      final cache = CellGeometryCache(budgetBytes: 180);
      final container = _setup(
        points: FakeMapNotifier(initialFar: [visible, band]),
        fetcher: fetcher,
        notifierFactory: () => PatinaVectorOverlayNotifier(
          apiKeyGetter: () => 'test-key',
          cache: cache,
        ),
      );
      final notifier = container.read(patinaVectorOverlayProvider.notifier);

      notifier.onCameraIdle(
        _poseAt(0, 0),
        _localCornerPairs(lat: 0, lng: 0, halfSpanDeg: 0.005),
        userLocation: (lat: 0, lng: 0),
      );
      await notifier.whenIdle();

      expect(
        container.read(patinaVectorOverlayProvider),
        hasLength(1),
        reason: 'the band shard must stay halted at the high-water mark',
      );

      // totalBytes (156) ~/ 2 = 78, floored to the 8MB default minimum —
      // comfortably clears the high-water mark again.
      notifier.onMemoryPressure();
      await notifier.whenIdle();

      expect(container.read(patinaVectorOverlayProvider), hasLength(2));
    });
  });

  test('onMemoryPressure resizes the cache, evicts, and re-evaluates the '
      'governor', () async {
    final cellA = _simpleCell('cellA', lat: 0, lng: 0);
    final cellB = _simpleCell('cellB', lat: 0.0005, lng: 0.0005);
    final fetcher = _ImmediateFetcher();
    final cache = CellGeometryCache(budgetBytes: 100000);
    final container = _setup(
      points: FakeMapNotifier(initialFar: [cellA, cellB]),
      fetcher: fetcher,
      notifierFactory: () => PatinaVectorOverlayNotifier(
        apiKeyGetter: () => 'test-key',
        cache: cache,
        minBudgetBytes: 200,
      ),
    );
    final notifier = container.read(patinaVectorOverlayProvider.notifier);

    notifier.onCameraIdle(
      _poseAt(0, 0),
      _localCornerPairs(lat: 0, lng: 0),
      userLocation: (lat: 0, lng: 0),
    );
    await notifier.whenIdle();
    expect(cache.totalBytes, 312); // two empty cells, 156 bytes each
    expect(cache.length, 2);

    // totalBytes (312) ~/ 2 = 156, floored up to minBudgetBytes (200) —
    // shrinks the budget below the current total, forcing real eviction.
    notifier.onMemoryPressure();

    expect(cache.budgetBytes, 200);
    expect(cache.totalBytes, lessThanOrEqualTo(200));
    expect(cache.length, 1);
  });

  test('gauges register on build and unregister on dispose', () {
    final probe = MemoryProbe();
    final container = ProviderContainer(
      overrides: [
        memoryProbeProvider.overrideWithValue(probe),
        mapDataProvider.overrideWith(() => FakeMapNotifier()),
        patinaTileFetcherProvider.overrideWithValue(_ImmediateFetcher()),
        patinaStylePaletteProvider.overrideWith((ref) => kDefaultBaseColors),
        patinaStyleLineWidthsProvider.overrideWith(
          (ref) => const <String, Object>{},
        ),
      ],
    );
    container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
    container.listen(patinaVectorOverlayProvider, (_, _) {});
    container.read(patinaVectorOverlayProvider);

    expect(
      probe.snapshot().gauges.keys,
      containsAll([
        'patinaVectorCacheBytes',
        'patinaVectorShardCount',
        'patinaVectorPublishedBytes',
      ]),
    );

    container.dispose(); // deliberately no addTearDown — disposed here

    expect(probe.snapshot().gauges, isEmpty);
  });

  test('the published-bytes gauge sums every published shard\'s packed '
      'geometry and shrinks when one shard is evicted', () async {
    final cellA = _simpleCell('cellA', lat: 0, lng: 0);
    // ~5.5km east of cellA — inside neither shard's view quad nor the
    // scheduler's band cap once the second settle below narrows to cellA
    // alone, so it evicts independently of cellA.
    final cellB = _simpleCell('cellB', lat: 0, lng: 0.05);
    final fetcher = _ImmediateFetcher();
    final probe = MemoryProbe();
    final container = ProviderContainer(
      overrides: [
        memoryProbeProvider.overrideWithValue(probe),
        mapDataProvider.overrideWith(
          () => FakeMapNotifier(initialFar: [cellA, cellB]),
        ),
        patinaTileFetcherProvider.overrideWithValue(fetcher),
        // shardSize: 1 so the two cells (well within one default shard's
        // capacity) still publish as two separate shards — the gauge sums
        // across shards, not within one.
        patinaVectorOverlayProvider.overrideWith(
          () => PatinaVectorOverlayNotifier(
            apiKeyGetter: () => 'test-key',
            scheduler: CellScheduler(shardSize: 1),
          ),
        ),
        patinaStylePaletteProvider.overrideWith((ref) => kDefaultBaseColors),
        patinaStyleLineWidthsProvider.overrideWith(
          (ref) => const <String, Object>{},
        ),
      ],
    );
    container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
    container.listen(patinaVectorOverlayProvider, (_, _) {});
    addTearDown(container.dispose);
    final notifier = container.read(patinaVectorOverlayProvider.notifier);

    // A wide quad centred between the two cells so both are visible and
    // both publish.
    notifier.onCameraIdle(
      _poseAt(0, 0.025),
      _localCornerPairs(lat: 0, lng: 0.025, halfSpanDeg: 0.03),
      userLocation: (lat: 0, lng: 0.025),
    );
    await notifier.whenIdle();

    final published = container.read(patinaVectorOverlayProvider);
    expect(published, hasLength(2));
    final expectedTotal = published.values
        .expand((frame) => frame.members)
        .fold<int>(0, (sum, member) => sum + member.$2.byteSizeBytes);
    expect(
      probe.snapshot().gauges['patinaVectorPublishedBytes'],
      expectedTotal,
    );

    // Narrow the quad and move the user to cellA alone — cellB is now
    // neither visible nor within band range and the dual eviction rule
    // drops its shard, cellA's own stays.
    notifier.onCameraIdle(
      _poseAt(0, 0),
      _localCornerPairs(lat: 0, lng: 0, halfSpanDeg: 0.005),
      userLocation: (lat: 0, lng: 0),
    );
    await notifier.whenIdle();

    final afterPublished = container.read(patinaVectorOverlayProvider);
    expect(afterPublished, hasLength(1));
    final expectedRemaining = afterPublished.values
        .expand((frame) => frame.members)
        .fold<int>(0, (sum, member) => sum + member.$2.byteSizeBytes);
    expect(
      probe.snapshot().gauges['patinaVectorPublishedBytes'],
      expectedRemaining,
    );
    expect(expectedRemaining, lessThan(expectedTotal));
  });

  test('a far-cell change alone (after an initial settle) drives '
      'scheduler-emitted builds', () async {
    final cell = _simpleCell('cellA');
    final fetcher = _ImmediateFetcher();
    final points = FakeMapNotifier();
    final container = _setup(
      points: points,
      fetcher: fetcher,
      notifierFactory: () => PatinaVectorOverlayNotifier(
        tileZoom: 0,
        apiKeyGetter: () => 'test-key',
      ),
    );
    final notifier = container.read(patinaVectorOverlayProvider.notifier);

    notifier.onCameraIdle(
      _poseAt(0, 0),
      _localCornerPairs(lat: 0, lng: 0),
      userLocation: (lat: 0, lng: 0),
    );
    await notifier.whenIdle();
    expect(container.read(patinaVectorOverlayProvider), isEmpty);
    expect(fetcher.callCount, 0);

    points.setFar([cell]);
    container.read(patinaVectorOverlayProvider);
    await notifier.whenIdle();

    expect(container.read(patinaVectorOverlayProvider), hasLength(1));
    expect(fetcher.callCount, 1);
  });

  test('a build failure fault-logs and calls onShardBuildFailed without '
      'publishing', () async {
    final cell = _simpleCell('cellA');
    final fetcher = _ThrowingFetcher();
    final scheduler = _RecordingScheduler();
    final sink = _RecordingFaultSink();
    faultLog.addSink(sink);

    final container = _setup(
      points: FakeMapNotifier(initialFar: [cell]),
      fetcher: fetcher,
      notifierFactory: () => PatinaVectorOverlayNotifier(
        tileZoom: 0,
        apiKeyGetter: () => 'test-key',
        scheduler: scheduler,
      ),
    );
    final notifier = container.read(patinaVectorOverlayProvider.notifier);

    notifier.onCameraIdle(
      _poseAt(0, 0),
      _localCornerPairs(lat: 0, lng: 0),
      userLocation: (lat: 0, lng: 0),
    );
    await notifier.whenIdle();

    expect(container.read(patinaVectorOverlayProvider), isEmpty);
    expect(scheduler.failedShardIds, [0]);
    expect(scheduler.builtShardIds, isEmpty);
    expect(sink.faults, isNotEmpty);
    expect(sink.faults.single.context, 'patinaVectorOverlay');
  });
}
