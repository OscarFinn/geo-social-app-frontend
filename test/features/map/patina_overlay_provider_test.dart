import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/patina_overlay_provider.dart';
import 'package:geo_social/features/map/patina_style_palette.dart';
import 'package:geo_social/features/map/patina_tiles.dart';

import '../../support/mvt_fixtures.dart';

/// Skips all GPS/network wiring — state is driven by [setFar] instead
/// (mirrors `clusters_provider_test.dart`'s own `FakeMapNotifier`). Most
/// scheduler/cache tests below don't care about far-cell content at all, so
/// [initialFar] lets them start past the empty-world guard without a
/// separate post-construction `setFar` dance.
class FakeMapNotifier extends MapNotifier {
  FakeMapNotifier({this.initialFar = const []});
  final List<FarCell> initialFar;
  @override
  MapState build() => MapState.initial().copyWith(far: initialFar);
  void setFar(List<FarCell> far) => state = state.copyWith(far: far);
}

/// Returns an empty tile immediately — enough to drive the compose
/// pipeline end to end without a real network call.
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

/// Fails the first fetch, succeeds afterwards — reproduces a transient
/// network failure mid-compose.
class _FlakyFetcher extends PatinaTileFetcher {
  int callCount = 0;

  @override
  Future<Uint8List> tileBytes(
    int z,
    int x,
    int y, {
    required String apiKey,
  }) async {
    callCount++;
    if (callCount == 1) throw Exception('transient network failure');
    return buildMvtBytes(const []);
  }
}

/// Records every call (in arrival order) and blocks each on its own
/// [Completer] until the test releases it — lets a test observe both
/// ordering and serial single-flight deterministically.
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

const _pose1 = CameraPosition(target: LatLng(0, 0), zoom: 10);

/// A small bounds box around [_pose1]'s target — any box works for
/// lifecycle tests, which pin the single-world-tile notifier (see
/// [_testNotifier]) so tile geometry never varies.
final _bounds1 = LatLngBounds(
  southwest: const LatLng(-0.01, -0.01),
  northeast: const LatLng(0.01, 0.01),
);

/// A tiny bounds box around [pose]'s target, small enough to resolve to
/// the single compose tile the pose was built for.
LatLngBounds _tinyBoundsAt(CameraPosition pose) => LatLngBounds(
  southwest: LatLng(pose.target.latitude - 1e-4, pose.target.longitude - 1e-4),
  northeast: LatLng(pose.target.latitude + 1e-4, pose.target.longitude + 1e-4),
);

/// [bounds]'s four corners as fallback-style corner pairs — the same
/// screen (0,0)/(W,0)/(0,H)/(W,H) <-> (maxLat,minLng)/(maxLat,maxLng)/
/// (minLat,minLng)/(minLat,maxLng) convention `map_screen`'s own region
/// fallback uses. An axis-aligned rectangle fits `GroundToScreen` exactly
/// (the pitch-0 degenerate case), so with `maxLodDrop` pinned to 0 the
/// quad path reproduces the bbox fallback's tile set exactly — the regression
/// anchor every adapted lifecycle test below relies on. Every call site
/// pins its LoD tunables explicitly; production defaults are not a test
/// contract.
List<CornerPair> _cornerPairsFor(
  LatLngBounds bounds, {
  double screenW = 400,
  double screenH = 800,
}) {
  final minLat = bounds.southwest.latitude;
  final maxLat = bounds.northeast.latitude;
  final minLng = bounds.southwest.longitude;
  final maxLng = bounds.northeast.longitude;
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

/// A pose centred on tile `(zc, x, y)`'s own centre, at a zoom high enough
/// that a tiny on-screen viewport (see call sites) resolves to that single
/// tile regardless of which compose grid zoom a test clamps to.
CameraPosition _poseForTile(int zc, int x, int y, {double zoom = 20}) {
  final b = tileLatLngBounds(zoom: zc, x: x, y: y);
  return CameraPosition(
    target: LatLng((b.minLat + b.maxLat) / 2, (b.minLng + b.maxLng) / 2),
    zoom: zoom,
  );
}

FarCell _farCell(String id) => FarCell(
  cellId: id,
  pulse: 0,
  patina: 10,
  friendIds: const [],
  lat: 0,
  lng: 0,
  boundary: Float64List.fromList([0.01, -0.01, 0.01, 0.01, -0.01, 0]),
);

/// Polls [condition] until it's true, rather than a fixed delay — composes
/// under test cross a real `Isolate.run`, so the exact number of event-loop
/// turns before a gate appears isn't something a test should hard-code.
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
  PatinaOverlayNotifier Function()? notifierFactory,
  FutureOr<Map<String, ui.Color>> Function(Ref ref)? paletteOverride,
}) {
  final container = ProviderContainer(
    overrides: [
      mapDataProvider.overrideWith(() => points),
      patinaTileFetcherProvider.overrideWithValue(fetcher),
      if (notifierFactory != null)
        patinaOverlayProvider.overrideWith(notifierFactory),
      // Always stubbed, even when a test doesn't care about the palette:
      // the real provider makes a network call gated on dotenv, which isn't
      // loaded in a unit test — left un-overridden it settles to an error
      // asynchronously and can race a *later* test's own settle.
      patinaStylePaletteProvider.overrideWith(
        paletteOverride ?? (ref) => kDefaultBaseColors,
      ),
    ],
  );
  addTearDown(container.dispose);
  // Force the fake notifier to be built immediately, mirroring
  // clusters_provider_test.dart's own container setup. patinaOverlayProvider
  // also needs an active listener of its own — without one, Riverpod leaves
  // a dependency change lazily invalidated instead of eagerly rebuilding,
  // same as it would with no widget ref.listen-ing it in production.
  container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);
  container.listen(patinaOverlayProvider, (_, _) {});
  return container;
}

/// A single global tile at every level (compose grid and data fetch alike):
/// any pose/viewport resolves to exactly compose tile `(0, 0, 0)` and data
/// tile `(0, 0)`, so tests that only care about the settle lifecycle (not
/// tile geometry) don't have to reason about it.
PatinaOverlayNotifier _testNotifier() => PatinaOverlayNotifier(
  maxLodDrop: 0,
  apiKeyGetter: () => 'test-key',
  tileZoom: 0,
  minComposeZoom: 0,
  maxComposeZoom: 0,
  ringDepth: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('needed set (pure) — axis-aligned fits (regression anchor)', () {
    test('explicit bounds resolve the exact visible tile set at the derived '
        'compose zoom', () {
      const pose = CameraPosition(target: LatLng(51.5, -0.12), zoom: 15.4);
      final bounds = LatLngBounds(
        southwest: const LatLng(51.494, -0.132),
        northeast: const LatLng(51.506, -0.108),
      );
      final needed = patinaNeededSetForPose(
        maxLodDrop: 0,
        pose,
        cornerPairs: _cornerPairsFor(bounds),
        ringDepth: 0,
      );

      expect(needed.visible.map((k) => k.zc).toSet(), {14}); // floor(15.4)-1

      final expectedVisible = tilesForBox(
        minLat: bounds.southwest.latitude,
        maxLat: bounds.northeast.latitude,
        minLng: bounds.southwest.longitude,
        maxLng: bounds.northeast.longitude,
        tileZoom: 14,
      ).map((t) => (zc: 14, x: t.x, y: t.y)).toSet();

      expect(needed.visible.toSet(), expectedVisible);
      expect(needed.prefetch, isEmpty);
    });

    test('crossing a floor(zoom) boundary changes the compose zoom', () {
      const below = CameraPosition(target: LatLng(0, 0), zoom: 14.999);
      const above = CameraPosition(target: LatLng(0, 0), zoom: 15.0);
      expect(
        patinaNeededSetForPose(
          maxLodDrop: 0,
          below,
          cornerPairs: _cornerPairsFor(_tinyBoundsAt(below)),
        ).visible.map((k) => k.zc).toSet(),
        {13},
      );
      expect(
        patinaNeededSetForPose(
          maxLodDrop: 0,
          above,
          cornerPairs: _cornerPairsFor(_tinyBoundsAt(above)),
        ).visible.map((k) => k.zc).toSet(),
        {14},
      );
    });

    test(
      'a corner tile at a 2x2 world gets exactly its 3 valid neighbours',
      () {
        final pose = _poseForTile(1, 0, 0);
        final needed = patinaNeededSetForPose(
          maxLodDrop: 0,
          pose,
          cornerPairs: _cornerPairsFor(_tinyBoundsAt(pose)),
          minComposeZoom: 1,
          maxComposeZoom: 1,
          ringDepth: 1,
        );

        expect(needed.visible.toSet(), {(zc: 1, x: 0, y: 0)});
        expect(needed.prefetch, {
          (zc: 1, x: 1, y: 0),
          (zc: 1, x: 0, y: 1),
          (zc: 1, x: 1, y: 1),
        });
      },
    );
  });

  group('needed set (pure) — true quad', () {
    test('a pitched, rotated settle covers the quad at mixed zooms, ordered '
        'by measured screen extent descending, with a same-zoom '
        'non-overlapping prefetch ring', () {
      final cam = _SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 60,
        bearingDeg: 30,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final pairs = cam.cornerPairs();
      // zoom 17 -> floor 17 -> composeZoomOffset 1 -> zc 16, matching
      // `fullZoom` in the geometry this fixture is known-good against
      // (test/core/engines/map_render/view_quad_test.dart's own pitch-60
      // case uses the same camera at fullZoom 16, maxDrop 2, T 600).
      const pose = CameraPosition(target: LatLng(0, 0), zoom: 17);

      final needed = patinaNeededSetForPose(
        pose,
        cornerPairs: pairs,
        maxLodDrop: 2,
        splitThresholdPx: 600,
        ringDepth: 1,
      );

      final zooms = needed.visible.map((k) => k.zc).toSet();
      expect(
        zooms.length,
        greaterThanOrEqualTo(2),
        reason: 'strong perspective must engage the LoD',
      );
      expect(zooms.every((z) => z >= 13 && z <= 16), isTrue);

      // Independent re-measure of each visible tile's screen extent (mirrors
      // view_quad_test.dart's own _measuredExtent) to check the ordering
      // contract without the internal LodTile.screenExtentPx.
      final fit = GroundToScreen.fromPairs(pairs)!;
      final quad = [
        pairs[0].ground,
        pairs[1].ground,
        pairs[3].ground,
        pairs[2].ground,
      ];
      double extentOf(PatinaTileKey k) {
        final clipped = clipTileToQuad(k.zc, k.x, k.y, quad);
        var minX = double.infinity, maxX = double.negativeInfinity;
        var minY = double.infinity, maxY = double.negativeInfinity;
        for (final p in clipped) {
          final s = fit.project(p.mx, p.my);
          minX = min(minX, s.sx);
          maxX = max(maxX, s.sx);
          minY = min(minY, s.sy);
          maxY = max(maxY, s.sy);
        }
        return max(maxX - minX, maxY - minY);
      }

      final extents = needed.visible.map(extentOf).toList();
      for (var i = 1; i < extents.length; i++) {
        expect(
          extents[i],
          lessThanOrEqualTo(extents[i - 1] + 1e-6),
          reason: 'visible must be ordered by extent descending',
        );
      }

      final visibleSet = needed.visible.toSet();
      final tilesPerSideAt = {for (final z in zooms) z: 1 << z};
      for (final p in needed.prefetch) {
        expect(visibleSet.contains(p), isFalse);
        expect(needed.visible.any((v) => _keysOverlap(p, v)), isFalse);
        expect(p.x, inInclusiveRange(0, tilesPerSideAt[p.zc]! - 1));
        expect(p.y, inInclusiveRange(0, tilesPerSideAt[p.zc]! - 1));
        expect(
          needed.visible.any(
            (v) =>
                v.zc == p.zc &&
                (p.x - v.x).abs() <= 1 &&
                (p.y - v.y).abs() <= 1,
          ),
          isTrue,
          reason: 'prefetch $p must sit beside a same-zoom visible tile',
        );
      }
    });

    test('a higher devicePixelRatio halves the effective split threshold, '
        'splitting the far field finer', () {
      final cam = _SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 60,
        bearingDeg: 30,
        fovDeg: 50,
        screenW: 393,
        screenH: 852,
      );
      final pairs = cam.cornerPairs();
      const pose = CameraPosition(target: LatLng(0, 0), zoom: 17);

      final dpr1 = patinaNeededSetForPose(
        pose,
        cornerPairs: pairs,
        maxLodDrop: 2,
        splitThresholdPx: 600,
        ringDepth: 1,
        devicePixelRatio: 1.0,
      );
      final dpr2 = patinaNeededSetForPose(
        pose,
        cornerPairs: pairs,
        maxLodDrop: 2,
        splitThresholdPx: 600,
        ringDepth: 1,
        devicePixelRatio: 2.0,
      );

      expect(dpr2.visible.length, greaterThan(dpr1.visible.length));
    });

    test('a degenerate (duplicate-corner) fit falls back to the axis-aligned '
        'bbox cover', () {
      final cam = _SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 45,
        bearingDeg: 0,
        fovDeg: 50,
        screenW: 400,
        screenH: 800,
      );
      final pairs = cam.cornerPairs();
      final degenerate = [pairs[0], pairs[1], pairs[2], pairs[2]];
      expect(GroundToScreen.fromPairs(degenerate), isNull); // sanity

      const pose = CameraPosition(target: LatLng(0, 0), zoom: 17);
      final needed = patinaNeededSetForPose(
        maxLodDrop: 0,
        pose,
        cornerPairs: degenerate,
        ringDepth: 1,
      );

      expect(
        needed.visible.toSet(),
        _expectedFallbackVisible(degenerate, zc: 16),
      );
    });

    test('forceAxisAlignedCoverage takes the bbox fallback even for a '
        'well-conditioned fit', () {
      final cam = _SyntheticCamera(
        groundX: 0.499644,
        groundY: 0.333320,
        height: 4e-5,
        pitchDeg: 45,
        bearingDeg: 0,
        fovDeg: 50,
        screenW: 400,
        screenH: 800,
      );
      final pairs = cam.cornerPairs();
      expect(GroundToScreen.fromPairs(pairs), isNotNull); // sanity

      const pose = CameraPosition(target: LatLng(0, 0), zoom: 17);
      final needed = patinaNeededSetForPose(
        maxLodDrop: 0,
        pose,
        cornerPairs: pairs,
        ringDepth: 1,
        forceAxisAlignedCoverage: true,
      );

      expect(needed.visible.toSet(), _expectedFallbackVisible(pairs, zc: 16));
    });
  });

  test(
    'while disabled, onCameraIdle fetches nothing and publishes no frame',
    () {
      final fetcher = _ImmediateFetcher();
      final container = _setup(
        points: FakeMapNotifier(),
        fetcher: fetcher,
        notifierFactory: _testNotifier,
      );
      // Enabled defaults true now — this test constructs the disabled state
      // explicitly rather than relying on it.
      container.read(patinaOverlayEnabledProvider.notifier).set(false);

      container
          .read(patinaOverlayProvider.notifier)
          .onCameraIdle(_pose1, _cornerPairsFor(_bounds1));

      expect(fetcher.callCount, 0);
      expect(container.read(patinaOverlayProvider), isEmpty);
    },
  );

  test('a pose forwarded while disabled survives disabled rebuilds and '
      'composes immediately on enable', () async {
    final fetcher = _ImmediateFetcher();
    final points = FakeMapNotifier();
    final container = _setup(
      points: points,
      fetcher: fetcher,
      notifierFactory: _testNotifier,
    );
    // Enabled defaults true now — this test constructs the disabled state
    // explicitly rather than relying on it.
    container.read(patinaOverlayEnabledProvider.notifier).set(false);

    final notifier = container.read(patinaOverlayProvider.notifier);
    notifier.onCameraIdle(_pose1, _cornerPairsFor(_bounds1));
    // A far-cell change while still disabled forces a disabled rebuild;
    // the remembered pose must survive it for enable to compose without
    // waiting on a fresh settle.
    points.setFar([_farCell('a')]);
    container.read(patinaOverlayProvider);
    expect(fetcher.callCount, 0);

    container.read(patinaOverlayEnabledProvider.notifier).set(true);
    container.read(patinaOverlayProvider);
    await notifier.whenIdle();

    expect(container.read(patinaOverlayProvider), isNotEmpty);
    expect(fetcher.callCount, greaterThan(0));
  });

  group('empty world guard', () {
    test(
      'enabled with zero far cells never fetches and publishes nothing',
      () async {
        final fetcher = _ImmediateFetcher();
        final container = _setup(
          points: FakeMapNotifier(),
          fetcher: fetcher,
          notifierFactory: _testNotifier,
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);

        final notifier = container.read(patinaOverlayProvider.notifier);
        notifier.onCameraIdle(_pose1, _cornerPairsFor(_bounds1));
        await notifier.whenIdle();

        expect(fetcher.callCount, 0);
        expect(container.read(patinaOverlayProvider), isEmpty);
      },
    );

    test('far cells arriving later compose normally — the guard only '
        'blocks a genuinely empty world', () async {
      final fetcher = _ImmediateFetcher();
      final points = FakeMapNotifier();
      final container = _setup(
        points: points,
        fetcher: fetcher,
        notifierFactory: _testNotifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);

      final notifier = container.read(patinaOverlayProvider.notifier);
      notifier.onCameraIdle(_pose1, _cornerPairsFor(_bounds1));
      await notifier.whenIdle();
      expect(fetcher.callCount, 0);
      expect(container.read(patinaOverlayProvider), isEmpty);

      points.setFar([_farCell('a')]);
      container.read(patinaOverlayProvider);
      await notifier.whenIdle();

      expect(fetcher.callCount, 1);
      expect(container.read(patinaOverlayProvider), isNotEmpty);
    });

    test('far cells disappearing again clears any published tiles', () async {
      final fetcher = _ImmediateFetcher();
      final points = FakeMapNotifier(initialFar: [_farCell('a')]);
      final container = _setup(
        points: points,
        fetcher: fetcher,
        notifierFactory: _testNotifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);

      final notifier = container.read(patinaOverlayProvider.notifier);
      notifier.onCameraIdle(_pose1, _cornerPairsFor(_bounds1));
      await notifier.whenIdle();
      expect(container.read(patinaOverlayProvider), isNotEmpty);

      points.setFar(const []);
      container.read(patinaOverlayProvider);
      await notifier.whenIdle();

      expect(container.read(patinaOverlayProvider), isEmpty);
    });
  });

  test('while enabled, a settle produces exactly one published tile', () async {
    final fetcher = _ImmediateFetcher();
    final container = _setup(
      points: FakeMapNotifier(initialFar: [_farCell('seed')]),
      fetcher: fetcher,
      notifierFactory: _testNotifier,
    );
    container.read(patinaOverlayEnabledProvider.notifier).set(true);

    final notifier = container.read(patinaOverlayProvider.notifier);
    notifier.onCameraIdle(_pose1, _cornerPairsFor(_bounds1));
    await notifier.whenIdle();

    final published = container.read(patinaOverlayProvider);
    expect(published, hasLength(1));
    expect(published.values.single.pngBytes, isNotEmpty);
    expect(fetcher.callCount, 1);
  });

  test('disabling after a frame was published clears it', () async {
    final fetcher = _ImmediateFetcher();
    final container = _setup(
      points: FakeMapNotifier(initialFar: [_farCell('seed')]),
      fetcher: fetcher,
      notifierFactory: _testNotifier,
    );
    container.read(patinaOverlayEnabledProvider.notifier).set(true);

    final notifier = container.read(patinaOverlayProvider.notifier);
    notifier.onCameraIdle(_pose1, _cornerPairsFor(_bounds1));
    await notifier.whenIdle();
    expect(container.read(patinaOverlayProvider), isNotEmpty);

    container.read(patinaOverlayEnabledProvider.notifier).set(false);

    expect(container.read(patinaOverlayProvider), isEmpty);
  });

  group('decode cache', () {
    // maxComposeTileCache: 1 forces every settle below to miss the
    // compose-tile cache and actually recompose, so these tests genuinely
    // exercise the *decode* cache underneath rather than being masked by
    // the higher-level compose-tile cache.
    PatinaOverlayNotifier notifier({required int maxDecodedTiles}) =>
        PatinaOverlayNotifier(
          maxLodDrop: 0,
          apiKeyGetter: () => 'test-key',
          tileZoom: 2,
          minComposeZoom: 2,
          maxComposeZoom: 2,
          ringDepth: 0,
          maxDecodedTiles: maxDecodedTiles,
          maxComposeTileCache: 1,
        );

    final poseA = _poseForTile(2, 1, 1);
    final poseB = _poseForTile(2, 2, 2);

    test(
      'a settle over a previously-decoded tile reuses it instead of refetching',
      () async {
        final fetcher = _ImmediateFetcher();
        final container = _setup(
          points: FakeMapNotifier(initialFar: [_farCell('seed')]),
          fetcher: fetcher,
          notifierFactory: () => notifier(maxDecodedTiles: 2),
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final n = container.read(patinaOverlayProvider.notifier);

        n.onCameraIdle(poseA, _cornerPairsFor(_tinyBoundsAt(poseA)));
        await n.whenIdle();
        expect(fetcher.callCount, 1);

        n.onCameraIdle(poseB, _cornerPairsFor(_tinyBoundsAt(poseB)));
        await n.whenIdle();
        expect(fetcher.callCount, 2);

        // Back to poseA's tile — both tiles fit under maxDecodedTiles: 2,
        // so this is a decode cache hit, not a third fetch.
        n.onCameraIdle(poseA, _cornerPairsFor(_tinyBoundsAt(poseA)));
        await n.whenIdle();
        expect(fetcher.callCount, 2);
      },
    );

    test(
      'maxDecodedTiles bounds the cache, evicting the least recently used tile',
      () async {
        final fetcher = _ImmediateFetcher();
        final container = _setup(
          points: FakeMapNotifier(initialFar: [_farCell('seed')]),
          fetcher: fetcher,
          notifierFactory: () => notifier(maxDecodedTiles: 1),
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final n = container.read(patinaOverlayProvider.notifier);

        n.onCameraIdle(poseA, _cornerPairsFor(_tinyBoundsAt(poseA)));
        await n.whenIdle();
        expect(fetcher.callCount, 1);

        // A decode-cache bound of 1 evicts poseA's tile the moment poseB's
        // is decoded.
        n.onCameraIdle(poseB, _cornerPairsFor(_tinyBoundsAt(poseB)));
        await n.whenIdle();
        expect(fetcher.callCount, 2);

        // poseA's decoded tile was evicted, so this settle must refetch it.
        n.onCameraIdle(poseA, _cornerPairsFor(_tinyBoundsAt(poseA)));
        await n.whenIdle();
        expect(fetcher.callCount, 3);
      },
    );
  });

  group('compose-tile cache', () {
    PatinaOverlayNotifier notifier({
      required int maxComposeTileCache,
      int maxDecodedTiles = kDefaultPatinaMaxDecodedTiles,
    }) => PatinaOverlayNotifier(
      maxLodDrop: 0,
      apiKeyGetter: () => 'test-key',
      tileZoom: 4,
      minComposeZoom: 4,
      maxComposeZoom: 4,
      ringDepth: 0,
      maxComposeTileCache: maxComposeTileCache,
      maxDecodedTiles: maxDecodedTiles,
    );

    final poseA = _poseForTile(4, 1, 1);
    final poseB = _poseForTile(4, 10, 10);

    test('revisiting a tile within the LRU bound reuses the cached frame '
        'instead of recomposing', () async {
      final fetcher = _ImmediateFetcher();
      final container = _setup(
        points: FakeMapNotifier(initialFar: [_farCell('seed')]),
        fetcher: fetcher,
        notifierFactory: () => notifier(maxComposeTileCache: 2),
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      n.onCameraIdle(poseA, _cornerPairsFor(_tinyBoundsAt(poseA)));
      await n.whenIdle();
      expect(fetcher.callCount, 1);

      n.onCameraIdle(poseB, _cornerPairsFor(_tinyBoundsAt(poseB)));
      await n.whenIdle();
      expect(fetcher.callCount, 2);

      n.onCameraIdle(poseA, _cornerPairsFor(_tinyBoundsAt(poseA)));
      await n.whenIdle();
      expect(fetcher.callCount, 2); // both fit under the bound of 2
    });

    test('maxComposeTileCache bounds the cache, evicting the least recently '
        'used tile', () async {
      final fetcher = _ImmediateFetcher();
      final container = _setup(
        points: FakeMapNotifier(initialFar: [_farCell('seed')]),
        fetcher: fetcher,
        // maxDecodedTiles: 1 too — otherwise a compose-tile-cache miss
        // would still hit the decode cache underneath and never refetch,
        // masking the very eviction this test is pinning.
        notifierFactory: () =>
            notifier(maxComposeTileCache: 1, maxDecodedTiles: 1),
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      n.onCameraIdle(poseA, _cornerPairsFor(_tinyBoundsAt(poseA)));
      await n.whenIdle();
      expect(fetcher.callCount, 1);

      n.onCameraIdle(poseB, _cornerPairsFor(_tinyBoundsAt(poseB)));
      await n.whenIdle();
      expect(fetcher.callCount, 2); // poseA's tile evicted

      n.onCameraIdle(poseA, _cornerPairsFor(_tinyBoundsAt(poseA)));
      await n.whenIdle();
      expect(fetcher.callCount, 3);
    });
  });

  group('scheduler', () {
    test('visible tiles compose before prefetch tiles, one at a time '
        '(serial single-flight)', () async {
      final fetcher = _RecordingGatedFetcher();
      final container = _setup(
        points: FakeMapNotifier(initialFar: [_farCell('seed')]),
        fetcher: fetcher,
        notifierFactory: () => PatinaOverlayNotifier(
          maxLodDrop: 0,
          apiKeyGetter: () => 'test-key',
          tileZoom: 1,
          minComposeZoom: 1,
          maxComposeZoom: 1,
          ringDepth: 1,
        ),
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      n.onCameraIdle(
        _poseForTile(1, 0, 0),
        _cornerPairsFor(_tinyBoundsAt(_poseForTile(1, 0, 0))),
      );

      await _waitUntil(() => fetcher.gates.isNotEmpty);
      expect(fetcher.calls, [(z: 1, x: 0, y: 0)]); // the visible tile only

      // Release one gate at a time — at every step, exactly one call
      // should be outstanding (serial), and the 3 that follow the visible
      // tile must all be its prefetch ring.
      for (var i = 0; i < 4; i++) {
        await _waitUntil(() => fetcher.gates.length > i);
        expect(fetcher.calls, hasLength(i + 1));
        fetcher.gates[i].complete();
      }
      await n.whenIdle();

      expect(fetcher.calls, hasLength(4));
      expect(fetcher.calls.first, (z: 1, x: 0, y: 0));
      expect(fetcher.calls.skip(1).toSet(), {
        (z: 1, x: 1, y: 0),
        (z: 1, x: 0, y: 1),
        (z: 1, x: 1, y: 1),
      });
    });

    test(
      'a needed-set change drops queued-but-stale jobs — an in-flight job '
      'still finishes, but jobs that never started are dropped, not fetched',
      () async {
        final fetcher = _RecordingGatedFetcher();
        final container = _setup(
          points: FakeMapNotifier(initialFar: [_farCell('seed')]),
          fetcher: fetcher,
          notifierFactory: () => PatinaOverlayNotifier(
            maxLodDrop: 0,
            apiKeyGetter: () => 'test-key',
            tileZoom: 3,
            minComposeZoom: 3,
            maxComposeZoom: 3,
            ringDepth: 1,
          ),
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final n = container.read(patinaOverlayProvider.notifier);

        // poseA's visible tile (3,3) plus its ring; poseB is far enough
        // away (7,7, clipped at the world edge) that none of poseA's ring
        // tiles are needed once poseB settles.
        n.onCameraIdle(
          _poseForTile(3, 3, 3),
          _cornerPairsFor(_tinyBoundsAt(_poseForTile(3, 3, 3))),
        );
        await _waitUntil(() => fetcher.gates.isNotEmpty);
        expect(fetcher.calls, [(z: 3, x: 3, y: 3)]);

        n.onCameraIdle(
          _poseForTile(3, 7, 7),
          _cornerPairsFor(_tinyBoundsAt(_poseForTile(3, 7, 7))),
        );

        // poseA's in-flight tile (3,3) still finishes...
        fetcher.gates[0].complete();
        // ...and the next tile composed must be poseB's own visible tile,
        // never one of poseA's now-stale ring tiles.
        await _waitUntil(() => fetcher.gates.length > 1);
        expect(fetcher.calls[1], (z: 3, x: 7, y: 7));

        // poseB's own visible tile plus its 3 (edge-clipped) ring
        // neighbours — release each as it starts, draining the queue.
        for (var completed = 1; completed < 5; completed++) {
          await _waitUntil(() => fetcher.gates.length > completed);
          fetcher.gates[completed].complete();
        }
        await n.whenIdle();

        // poseA's ring neighbours (2..4 x 2..4, minus (3,3) itself) never
        // appear anywhere in the call log.
        final poseARing = {
          for (var x = 2; x <= 4; x++)
            for (var y = 2; y <= 4; y++)
              if (!(x == 3 && y == 3)) (z: 3, x: x, y: y),
        };
        expect(fetcher.calls.toSet().intersection(poseARing), isEmpty);
      },
    );

    test(
      'whenIdle waits for the whole queue, not just the in-flight job',
      () async {
        final fetcher = _RecordingGatedFetcher();
        final container = _setup(
          points: FakeMapNotifier(initialFar: [_farCell('seed')]),
          fetcher: fetcher,
          notifierFactory: () => PatinaOverlayNotifier(
            maxLodDrop: 0,
            apiKeyGetter: () => 'test-key',
            tileZoom: 1,
            minComposeZoom: 1,
            maxComposeZoom: 1,
            ringDepth: 1,
          ),
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final n = container.read(patinaOverlayProvider.notifier);

        n.onCameraIdle(
          _poseForTile(1, 0, 0),
          _cornerPairsFor(_tinyBoundsAt(_poseForTile(1, 0, 0))),
        );

        var idleResolved = false;
        final idleFuture = n.whenIdle().then((_) => idleResolved = true);

        await _waitUntil(() => fetcher.gates.isNotEmpty);
        fetcher.gates[0].complete(); // the visible tile finishes
        await _waitUntil(() => fetcher.gates.length > 1);
        expect(idleResolved, isFalse); // 3 prefetch tiles still queued

        for (var i = 1; i < 4; i++) {
          await _waitUntil(() => fetcher.gates.length > i);
          fetcher.gates[i].complete();
        }
        await idleFuture;
        expect(idleResolved, isTrue);
      },
    );
  });

  group('content version', () {
    test('a far-cell change recomposes the current tile without '
        'refetching its already-decoded data', () async {
      final fetcher = _ImmediateFetcher();
      final points = FakeMapNotifier(initialFar: [_farCell('seed')]);
      final container = _setup(
        points: points,
        fetcher: fetcher,
        notifierFactory: _testNotifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      var publishCount = 0;
      container.listen(patinaOverlayProvider, (prev, next) {
        if (next.isNotEmpty) publishCount++;
      });

      n.onCameraIdle(_pose1, _cornerPairsFor(_bounds1));
      await n.whenIdle();
      expect(publishCount, 1);
      expect(fetcher.callCount, 1);

      points.setFar([_farCell('a')]);
      // A bare ProviderContainer has no widget tree/frame scheduler flushing
      // pending rebuilds — production's `ref.listen` inside map_screen gets
      // that flush from Flutter's own frame callbacks, but a test has to
      // force it with an explicit read.
      container.read(patinaOverlayProvider);
      await n.whenIdle();

      expect(publishCount, 2);
      // Same tile as the first compose — the decode cache means this
      // recompose never refetches it.
      expect(fetcher.callCount, 1);
    });

    test('a far-cell change recomposes only the currently-needed tile, '
        'leaving an out-of-range cached tile untouched', () async {
      final fetcher = _ImmediateFetcher();
      final points = FakeMapNotifier(initialFar: [_farCell('seed')]);
      final container = _setup(
        points: points,
        fetcher: fetcher,
        notifierFactory: () => PatinaOverlayNotifier(
          maxLodDrop: 0,
          apiKeyGetter: () => 'test-key',
          tileZoom: 3,
          minComposeZoom: 3,
          maxComposeZoom: 3,
          ringDepth: 0,
        ),
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      n.onCameraIdle(
        _poseForTile(3, 1, 1),
        _cornerPairsFor(_tinyBoundsAt(_poseForTile(3, 1, 1))),
      );
      await n.whenIdle();
      n.onCameraIdle(
        _poseForTile(3, 6, 6),
        _cornerPairsFor(_tinyBoundsAt(_poseForTile(3, 6, 6))),
      );
      await n.whenIdle();
      expect(fetcher.callCount, 2); // one fetch per distinct tile

      final curSourceId = patinaTileSourceId((zc: 3, x: 6, y: 6));
      final versionBefore = container
          .read(patinaOverlayProvider)[curSourceId]!
          .version;

      points.setFar([_farCell('a')]);
      container.read(patinaOverlayProvider);
      await n.whenIdle();

      // The out-of-range tile needs no fresh network data at all — a
      // version bump alone never needs new basemap bytes, whether or not a
      // tile recomposes — so this alone can't prove which tile recomposed.
      expect(fetcher.callCount, 2);
      // What proves it: the still-visible tile's own version has moved on.
      final versionAfter = container
          .read(patinaOverlayProvider)[curSourceId]!
          .version;
      expect(versionAfter, greaterThan(versionBefore));
    });

    test('style palette', () async {
      final fetcher = _ImmediateFetcher();
      final paletteCompleter = Completer<Map<String, ui.Color>>();
      final container = _setup(
        points: FakeMapNotifier(initialFar: [_farCell('seed')]),
        fetcher: fetcher,
        notifierFactory: _testNotifier,
        paletteOverride: (ref) => paletteCompleter.future,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final notifier = container.read(patinaOverlayProvider.notifier);

      var publishCount = 0;
      container.listen(patinaOverlayProvider, (prev, next) {
        if (next.isNotEmpty) publishCount++;
      });

      notifier.onCameraIdle(_pose1, _cornerPairsFor(_bounds1));
      await notifier.whenIdle();
      expect(publishCount, 1);
      expect(notifier.originals, kDefaultBaseColors);
      expect(
        notifier.referenceHueDeg,
        srgbToOklch(kDefaultBaseColors['background']!).h,
      );

      final loadedBackground = const ui.Color(0xFF224488);
      final loadedPalette = {
        for (final cls in kBaseColorClasses) cls: const ui.Color(0xFF112233),
        'background': loadedBackground,
      };
      paletteCompleter.complete(loadedPalette);
      // Lets the now-resolved future's completion callback run before the
      // explicit read below forces Riverpod to propagate it — a bare
      // ProviderContainer has no frame scheduler to do this on its own
      // (same rationale as the far-cell change test above).
      await Future<void>.delayed(Duration.zero);
      container.read(patinaOverlayProvider);
      await notifier.whenIdle();

      expect(publishCount, 2);
      expect(notifier.originals, loadedPalette);
      expect(notifier.referenceHueDeg, srgbToOklch(loadedBackground).h);
    });

    test('a palette fetch failure never blocks composing — the fallback is '
        'used immediately and no recompose is forced by the error', () async {
      final fetcher = _ImmediateFetcher();
      final container = _setup(
        points: FakeMapNotifier(initialFar: [_farCell('seed')]),
        fetcher: fetcher,
        notifierFactory: _testNotifier,
        paletteOverride: (ref) => Future<Map<String, ui.Color>>.error(
          Exception('style fetch failed'),
        ),
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final notifier = container.read(patinaOverlayProvider.notifier);

      notifier.onCameraIdle(_pose1, _cornerPairsFor(_bounds1));
      await notifier.whenIdle();

      expect(container.read(patinaOverlayProvider), isNotEmpty);
      expect(notifier.originals, kDefaultBaseColors);
    });
  });

  group('band change', () {
    test('an old on-screen tile stays published until every new tile covering '
        'it is ready, then is removed', () async {
      final fetcher = _RecordingGatedFetcher();
      final container = _setup(
        points: FakeMapNotifier(initialFar: [_farCell('seed')]),
        fetcher: fetcher,
        notifierFactory: () => PatinaOverlayNotifier(
          maxLodDrop: 0,
          apiKeyGetter: () => 'test-key',
          tileZoom: 14,
          minComposeZoom: 13,
          maxComposeZoom: 14,
          ringDepth: 0,
        ),
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      final childBounds = tileLatLngBounds(zoom: 14, x: 100, y: 100);
      final lat = (childBounds.minLat + childBounds.maxLat) / 2;
      final lng = (childBounds.minLng + childBounds.maxLng) / 2;

      // zoom 15.5 -> composeZoom 14 -> tile (14, 100, 100).
      final settled15 = CameraPosition(target: LatLng(lat, lng), zoom: 15.5);
      n.onCameraIdle(settled15, _cornerPairsFor(_tinyBoundsAt(settled15)));
      await _waitUntil(() => fetcher.gates.isNotEmpty);
      fetcher.gates[0].complete();
      await n.whenIdle();

      final oldSourceId = patinaTileSourceId((zc: 14, x: 100, y: 100));
      expect(
        container.read(patinaOverlayProvider).containsKey(oldSourceId),
        isTrue,
      );

      // zoom 14.5 -> composeZoom 13 -> the exact parent tile (13, 50, 50).
      // It needs 4 data tiles at the fixed z14 fetch zoom; one — (100,
      // 100) — is already decode-cached from the settle above, so exactly
      // 3 fresh fetches are outstanding while it composes.
      final settled14 = CameraPosition(target: LatLng(lat, lng), zoom: 14.5);
      n.onCameraIdle(settled14, _cornerPairsFor(_tinyBoundsAt(settled14)));
      await _waitUntil(() => fetcher.gates.length == 4);

      final newSourceId = patinaTileSourceId((zc: 13, x: 50, y: 50));
      // Still composing the new tile — the old one must not have
      // flashed away.
      expect(
        container.read(patinaOverlayProvider).containsKey(oldSourceId),
        isTrue,
      );
      expect(
        container.read(patinaOverlayProvider).containsKey(newSourceId),
        isFalse,
      );

      for (var i = 1; i < 4; i++) {
        fetcher.gates[i].complete();
      }
      await n.whenIdle();

      final finalSnapshot = container.read(patinaOverlayProvider);
      expect(finalSnapshot.containsKey(newSourceId), isTrue);
      expect(finalSnapshot.containsKey(oldSourceId), isFalse);
    });

    test('the reverse (coarsen-to-fine) transition: a coarse tile stays '
        'published until every one of the several finer tiles covering it '
        'has published', () async {
      final fetcher = _RecordingGatedFetcher();
      final container = _setup(
        points: FakeMapNotifier(initialFar: [_farCell('seed')]),
        fetcher: fetcher,
        notifierFactory: () => PatinaOverlayNotifier(
          maxLodDrop: 0,
          apiKeyGetter: () => 'test-key',
          tileZoom: 14,
          minComposeZoom: 13,
          maxComposeZoom: 14,
          ringDepth: 0,
          // Forces every data tile to miss the decode cache, so each of
          // the 4 finer composes below issues its own gateable fetch
          // rather than resolving instantly off the coarse tile's cache.
          maxDecodedTiles: 0,
        ),
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      final oldBounds = tileLatLngBounds(zoom: 13, x: 50, y: 50);
      final lat = (oldBounds.minLat + oldBounds.maxLat) / 2;
      final lng = (oldBounds.minLng + oldBounds.maxLng) / 2;
      final oldSourceId = patinaTileSourceId((zc: 13, x: 50, y: 50));
      final childKeys = [
        (zc: 14, x: 100, y: 100),
        (zc: 14, x: 101, y: 100),
        (zc: 14, x: 100, y: 101),
        (zc: 14, x: 101, y: 101),
      ];
      int childrenPublishedCount() {
        final published = container.read(patinaOverlayProvider);
        return childKeys
            .where((k) => published.containsKey(patinaTileSourceId(k)))
            .length;
      }

      // zoom 14.5 -> composeZoom 13 -> the coarse tile (13, 50, 50); its 4
      // data tiles (== its 4 z14 children) all miss the decode cache.
      final settledCoarse = CameraPosition(
        target: LatLng(lat, lng),
        zoom: 14.5,
      );
      n.onCameraIdle(
        settledCoarse,
        _cornerPairsFor(_tinyBoundsAt(settledCoarse)),
      );
      await _waitUntil(() => fetcher.gates.length == 4);
      for (final gate in fetcher.gates) {
        gate.complete();
      }
      await n.whenIdle();
      expect(
        container.read(patinaOverlayProvider).containsKey(oldSourceId),
        isTrue,
      );

      // zoom 15.5 -> composeZoom 14 -> exactly the coarse tile's 4
      // children — the box is shrunk a hair off the coarse tile's own
      // outer edge so it can't spill into a neighbouring z13 tile's
      // children (tilesForBox treats an exact shared edge as belonging to
      // the tile east/south of it).
      final latMargin = (oldBounds.maxLat - oldBounds.minLat) * 0.001;
      final lngMargin = (oldBounds.maxLng - oldBounds.minLng) * 0.001;
      final childrenBounds = LatLngBounds(
        southwest: LatLng(
          oldBounds.minLat + latMargin,
          oldBounds.minLng + lngMargin,
        ),
        northeast: LatLng(
          oldBounds.maxLat - latMargin,
          oldBounds.maxLng - lngMargin,
        ),
      );
      final settledFine = CameraPosition(target: LatLng(lat, lng), zoom: 15.5);
      n.onCameraIdle(settledFine, _cornerPairsFor(childrenBounds));

      // Serial single-flight: releasing one child's fetch at a time lets
      // each finish and publish before the next starts composing.
      for (var i = 0; i < 3; i++) {
        await _waitUntil(() => fetcher.gates.length == 5 + i);
        fetcher.gates[4 + i].complete();
        await _waitUntil(() => childrenPublishedCount() == i + 1);
        expect(
          container.read(patinaOverlayProvider).containsKey(oldSourceId),
          isTrue,
          reason:
              'only ${i + 1}/4 children published — old tile must '
              'survive',
        );
      }

      await _waitUntil(() => fetcher.gates.length == 8);
      fetcher.gates[7].complete();
      await n.whenIdle();

      final finalSnapshot = container.read(patinaOverlayProvider);
      expect(finalSnapshot.containsKey(oldSourceId), isFalse);
      for (final key in childKeys) {
        expect(finalSnapshot.containsKey(patinaTileSourceId(key)), isTrue);
      }
    });

    test(
      'a same-zoom pan removes a tile once it is no longer on screen',
      () async {
        final fetcher = _ImmediateFetcher();
        final container = _setup(
          points: FakeMapNotifier(initialFar: [_farCell('seed')]),
          fetcher: fetcher,
          notifierFactory: () => PatinaOverlayNotifier(
            maxLodDrop: 0,
            apiKeyGetter: () => 'test-key',
            tileZoom: 5,
            minComposeZoom: 5,
            maxComposeZoom: 5,
            ringDepth: 0,
          ),
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final n = container.read(patinaOverlayProvider.notifier);

        final oldSourceId = patinaTileSourceId((zc: 5, x: 4, y: 4));
        n.onCameraIdle(
          _poseForTile(5, 4, 4),
          _cornerPairsFor(_tinyBoundsAt(_poseForTile(5, 4, 4))),
        );
        await n.whenIdle();
        expect(
          container.read(patinaOverlayProvider).containsKey(oldSourceId),
          isTrue,
        );

        n.onCameraIdle(
          _poseForTile(5, 20, 20),
          _cornerPairsFor(_tinyBoundsAt(_poseForTile(5, 20, 20))),
        );
        await n.whenIdle();

        expect(
          container.read(patinaOverlayProvider).containsKey(oldSourceId),
          isFalse,
        );
      },
    );
  });

  group('failure', () {
    test('a flaky fetcher leaves no cache entry — the same settle '
        'recomposes instead of skipping', () async {
      final fetcher = _FlakyFetcher();
      final container = _setup(
        points: FakeMapNotifier(initialFar: [_farCell('seed')]),
        fetcher: fetcher,
        notifierFactory: () => PatinaOverlayNotifier(
          maxLodDrop: 0,
          apiKeyGetter: () => 'test-key',
          tileZoom: 6,
          minComposeZoom: 6,
          maxComposeZoom: 6,
          ringDepth: 0,
        ),
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);
      final pose = _poseForTile(6, 20, 20);

      n.onCameraIdle(pose, _cornerPairsFor(_tinyBoundsAt(pose)));
      await n.whenIdle();
      expect(container.read(patinaOverlayProvider), isEmpty);

      n.onCameraIdle(pose, _cornerPairsFor(_tinyBoundsAt(pose)));
      await n.whenIdle();

      expect(fetcher.callCount, 2);
      expect(container.read(patinaOverlayProvider), isNotEmpty);
    });
  });
}

/// A real pinhole camera over a flat ground plane — the same fixture as
/// `test/core/engines/map_render/view_quad_test.dart`'s own
/// `_SyntheticCamera`, trimmed to what the needed-set tests above need
/// (just the corner unprojection production actually receives).
class _SyntheticCamera {
  _SyntheticCamera({
    required this.groundX,
    required this.groundY,
    required this.height,
    required double pitchDeg,
    required double bearingDeg,
    required double fovDeg,
    required this.screenW,
    required this.screenH,
  }) {
    final p = pitchDeg * pi / 180;
    final b = bearingDeg * pi / 180;
    _view = (x: sin(b) * sin(p), y: cos(b) * sin(p), z: -cos(p));
    _right = (x: cos(b), y: -sin(b), z: 0);
    _imageDown = _cross(_view, _right);
    _focal = (screenH / 2) / tan(fovDeg * pi / 180 / 2);
  }

  final double groundX;
  final double groundY;
  final double height;
  final double screenW;
  final double screenH;

  late final ({double x, double y, double z}) _view;
  late final ({double x, double y, double z}) _right;
  late final ({double x, double y, double z}) _imageDown;
  late final double _focal;

  ({double mx, double my}) unprojectScreen(double sx, double sy) {
    final a = (sx - screenW / 2) / _focal;
    final c = (sy - screenH / 2) / _focal;
    final dir = (
      x: _right.x * a + _imageDown.x * c + _view.x,
      y: _right.y * a + _imageDown.y * c + _view.y,
      z: _right.z * a + _imageDown.z * c + _view.z,
    );
    assert(dir.z < 0, 'screen point looks above the horizon');
    final t = height / -dir.z;
    return (mx: groundX + dir.x * t, my: groundY + dir.y * t);
  }

  /// The four screen corners unprojected to ground — the exact shape of the
  /// production input (toLatLng on each corner at settle).
  List<CornerPair> cornerPairs() => [
    for (final s in [
      (sx: 0.0, sy: 0.0),
      (sx: screenW, sy: 0.0),
      (sx: 0.0, sy: screenH),
      (sx: screenW, sy: screenH),
    ])
      (ground: unprojectScreen(s.sx, s.sy), screen: s),
  ];
}

({double x, double y, double z}) _cross(
  ({double x, double y, double z}) a,
  ({double x, double y, double z}) b,
) => (
  x: a.y * b.z - a.z * b.y,
  y: a.z * b.x - a.x * b.z,
  z: a.x * b.y - a.y * b.x,
);

/// Independent re-implementation of the production ancestor/descendant
/// overlap check, so the prefetch-exclusion assertions above don't just
/// call the code under test on itself.
bool _keysOverlap(PatinaTileKey a, PatinaTileKey b) {
  if (a.zc == b.zc) return a.x == b.x && a.y == b.y;
  final coarser = a.zc < b.zc ? a : b;
  final finer = a.zc < b.zc ? b : a;
  final shift = finer.zc - coarser.zc;
  return (finer.x >> shift) == coarser.x && (finer.y >> shift) == coarser.y;
}

/// The bbox-fallback visible set for [pairs]' own ground corners at [zc] —
/// an independent re-derivation (via the already-trusted [tilesForBox] plus
/// the mercator inverse) of what `patinaNeededSetForPose`'s fallback branch
/// should produce, used to pin the degenerate-fit and
/// `forceAxisAlignedCoverage` tests against a value other than the
/// function's own output.
Set<PatinaTileKey> _expectedFallbackVisible(
  List<CornerPair> pairs, {
  required int zc,
}) {
  final ground = [for (final p in pairs) p.ground];
  final westmost = ground.map((p) => p.mx).reduce(min);
  final eastmost = ground.map((p) => p.mx).reduce(max);
  final northmost = ground.map((p) => p.my).reduce(min);
  final southmost = ground.map((p) => p.my).reduce(max);
  return tilesForBox(
    minLat: latDegFromMercatorYFraction(southmost),
    maxLat: latDegFromMercatorYFraction(northmost),
    minLng: westmost * 360 - 180,
    maxLng: eastmost * 360 - 180,
    tileZoom: zc,
  ).map((t) => (zc: zc, x: t.x, y: t.y)).toSet();
}
