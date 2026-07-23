import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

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
const _vw = 800.0;
const _vh = 1200.0;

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

/// Independently recomputes the on-screen viewport bounds
/// [patinaNeededSetForPose] derives internally, so a needed-set test can
/// assert against the exact tile set the production formula ought to
/// produce rather than a hand-picked one.
({double minLat, double maxLat, double minLng, double maxLng})
_expectedViewportBounds(
  CameraPosition pose,
  double viewportWidthPx,
  double viewportHeightPx, {
  double pitchSpanFactorCap = kDefaultPatinaPitchSpanFactorCap,
}) {
  final lat = pose.target.latitude;
  final lng = pose.target.longitude;
  final viewportDimensionPx = max(viewportWidthPx, viewportHeightPx);
  final metresPerLogicalPx =
      kMetresPerPixelEquatorZoom0Tile512 *
      cos(lat * pi / 180) /
      pow(2, pose.zoom);
  final pitchFactor = min(1 / cos(pose.tilt * pi / 180), pitchSpanFactorCap);
  final halfSpanMetres =
      viewportDimensionPx / 2 * pitchFactor * metresPerLogicalPx;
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
  apiKeyGetter: () => 'test-key',
  tileZoom: 0,
  minComposeZoom: 0,
  maxComposeZoom: 0,
  ringDepth: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('needed set (pure)', () {
    test('an explicit pose/viewport resolves the exact visible tile set at '
        'the derived compose zoom', () {
      const pose = CameraPosition(target: LatLng(51.5, -0.12), zoom: 15.4);
      final needed = patinaNeededSetForPose(
        pose,
        viewportWidthPx: 800,
        viewportHeightPx: 1200,
        ringDepth: 0,
      );

      expect(needed.composeZoom, 14); // floor(15.4) - 1

      final bounds = _expectedViewportBounds(pose, 800, 1200);
      final expectedVisible = tilesForBox(
        minLat: bounds.minLat,
        maxLat: bounds.maxLat,
        minLng: bounds.minLng,
        maxLng: bounds.maxLng,
        tileZoom: 14,
      ).map((t) => (zc: 14, x: t.x, y: t.y)).toSet();

      expect(needed.visible, expectedVisible);
      expect(needed.prefetch, isEmpty);
    });

    test('crossing a floor(zoom) boundary changes the compose zoom', () {
      const below = CameraPosition(target: LatLng(0, 0), zoom: 14.999);
      const above = CameraPosition(target: LatLng(0, 0), zoom: 15.0);
      expect(
        patinaNeededSetForPose(
          below,
          viewportWidthPx: 10,
          viewportHeightPx: 10,
        ).composeZoom,
        13,
      );
      expect(
        patinaNeededSetForPose(
          above,
          viewportWidthPx: 10,
          viewportHeightPx: 10,
        ).composeZoom,
        14,
      );
    });

    test('a pitched pose strictly widens the visible set', () {
      const flat = CameraPosition(target: LatLng(51.5, -0.12), zoom: 15.4);
      const pitched = CameraPosition(
        target: LatLng(51.5, -0.12),
        zoom: 15.4,
        tilt: 45,
      );
      final flatNeeded = patinaNeededSetForPose(
        flat,
        viewportWidthPx: 800,
        viewportHeightPx: 1200,
        ringDepth: 0,
      );
      final pitchedNeeded = patinaNeededSetForPose(
        pitched,
        viewportWidthPx: 800,
        viewportHeightPx: 1200,
        ringDepth: 0,
      );

      expect(pitchedNeeded.composeZoom, flatNeeded.composeZoom);
      expect(
        pitchedNeeded.visible.length,
        greaterThan(flatNeeded.visible.length),
      );
      expect(pitchedNeeded.visible.containsAll(flatNeeded.visible), isTrue);
    });

    test(
      'a corner tile at a 2x2 world gets exactly its 3 valid neighbours',
      () {
        final pose = _poseForTile(1, 0, 0);
        final needed = patinaNeededSetForPose(
          pose,
          viewportWidthPx: 1,
          viewportHeightPx: 1,
          minComposeZoom: 1,
          maxComposeZoom: 1,
          ringDepth: 1,
        );

        expect(needed.composeZoom, 1);
        expect(needed.visible, {(zc: 1, x: 0, y: 0)});
        expect(needed.prefetch, {
          (zc: 1, x: 1, y: 0),
          (zc: 1, x: 0, y: 1),
          (zc: 1, x: 1, y: 1),
        });
      },
    );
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
          .onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);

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
    notifier.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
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
        notifier.onCameraIdle(
          _pose1,
          viewportWidthPx: _vw,
          viewportHeightPx: _vh,
        );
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
      notifier.onCameraIdle(
        _pose1,
        viewportWidthPx: _vw,
        viewportHeightPx: _vh,
      );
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
      notifier.onCameraIdle(
        _pose1,
        viewportWidthPx: _vw,
        viewportHeightPx: _vh,
      );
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
    notifier.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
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
    notifier.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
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

        n.onCameraIdle(poseA, viewportWidthPx: 1, viewportHeightPx: 1);
        await n.whenIdle();
        expect(fetcher.callCount, 1);

        n.onCameraIdle(poseB, viewportWidthPx: 1, viewportHeightPx: 1);
        await n.whenIdle();
        expect(fetcher.callCount, 2);

        // Back to poseA's tile — both tiles fit under maxDecodedTiles: 2,
        // so this is a decode cache hit, not a third fetch.
        n.onCameraIdle(poseA, viewportWidthPx: 1, viewportHeightPx: 1);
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

        n.onCameraIdle(poseA, viewportWidthPx: 1, viewportHeightPx: 1);
        await n.whenIdle();
        expect(fetcher.callCount, 1);

        // A decode-cache bound of 1 evicts poseA's tile the moment poseB's
        // is decoded.
        n.onCameraIdle(poseB, viewportWidthPx: 1, viewportHeightPx: 1);
        await n.whenIdle();
        expect(fetcher.callCount, 2);

        // poseA's decoded tile was evicted, so this settle must refetch it.
        n.onCameraIdle(poseA, viewportWidthPx: 1, viewportHeightPx: 1);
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

      n.onCameraIdle(poseA, viewportWidthPx: 1, viewportHeightPx: 1);
      await n.whenIdle();
      expect(fetcher.callCount, 1);

      n.onCameraIdle(poseB, viewportWidthPx: 1, viewportHeightPx: 1);
      await n.whenIdle();
      expect(fetcher.callCount, 2);

      n.onCameraIdle(poseA, viewportWidthPx: 1, viewportHeightPx: 1);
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

      n.onCameraIdle(poseA, viewportWidthPx: 1, viewportHeightPx: 1);
      await n.whenIdle();
      expect(fetcher.callCount, 1);

      n.onCameraIdle(poseB, viewportWidthPx: 1, viewportHeightPx: 1);
      await n.whenIdle();
      expect(fetcher.callCount, 2); // poseA's tile evicted

      n.onCameraIdle(poseA, viewportWidthPx: 1, viewportHeightPx: 1);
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
        viewportWidthPx: 1,
        viewportHeightPx: 1,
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
          viewportWidthPx: 1,
          viewportHeightPx: 1,
        );
        await _waitUntil(() => fetcher.gates.isNotEmpty);
        expect(fetcher.calls, [(z: 3, x: 3, y: 3)]);

        n.onCameraIdle(
          _poseForTile(3, 7, 7),
          viewportWidthPx: 1,
          viewportHeightPx: 1,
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
          viewportWidthPx: 1,
          viewportHeightPx: 1,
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

      n.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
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
        viewportWidthPx: 1,
        viewportHeightPx: 1,
      );
      await n.whenIdle();
      n.onCameraIdle(
        _poseForTile(3, 6, 6),
        viewportWidthPx: 1,
        viewportHeightPx: 1,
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

      notifier.onCameraIdle(
        _pose1,
        viewportWidthPx: _vw,
        viewportHeightPx: _vh,
      );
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

      notifier.onCameraIdle(
        _pose1,
        viewportWidthPx: _vw,
        viewportHeightPx: _vh,
      );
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
      n.onCameraIdle(
        CameraPosition(target: LatLng(lat, lng), zoom: 15.5),
        viewportWidthPx: 1,
        viewportHeightPx: 1,
      );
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
      n.onCameraIdle(
        CameraPosition(target: LatLng(lat, lng), zoom: 14.5),
        viewportWidthPx: 1,
        viewportHeightPx: 1,
      );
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

    test(
      'a same-zoom pan removes a tile once it is no longer on screen',
      () async {
        final fetcher = _ImmediateFetcher();
        final container = _setup(
          points: FakeMapNotifier(initialFar: [_farCell('seed')]),
          fetcher: fetcher,
          notifierFactory: () => PatinaOverlayNotifier(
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
          viewportWidthPx: 1,
          viewportHeightPx: 1,
        );
        await n.whenIdle();
        expect(
          container.read(patinaOverlayProvider).containsKey(oldSourceId),
          isTrue,
        );

        n.onCameraIdle(
          _poseForTile(5, 20, 20),
          viewportWidthPx: 1,
          viewportHeightPx: 1,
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

      n.onCameraIdle(pose, viewportWidthPx: 1, viewportHeightPx: 1);
      await n.whenIdle();
      expect(container.read(patinaOverlayProvider), isEmpty);

      n.onCameraIdle(pose, viewportWidthPx: 1, viewportHeightPx: 1);
      await n.whenIdle();

      expect(fetcher.callCount, 2);
      expect(container.read(patinaOverlayProvider), isNotEmpty);
    });
  });
}
