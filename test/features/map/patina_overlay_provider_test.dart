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
/// (mirrors `clusters_provider_test.dart`'s own `FakeMapNotifier`).
class FakeMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();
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

/// Blocks every fetch on its own [Completer] until the test releases it,
/// reproducing an overlapping-settle race deterministically.
class _GatedFetcher extends PatinaTileFetcher {
  final List<Completer<void>> gates = [];

  @override
  Future<Uint8List> tileBytes(
    int z,
    int x,
    int y, {
    required String apiKey,
  }) async {
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    return buildMvtBytes(const []);
  }
}

const _pose1 = CameraPosition(target: LatLng(0, 0), zoom: 10);
const _vw = 800.0;
const _vh = 1200.0;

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
      if (paletteOverride != null)
        patinaStylePaletteProvider.overrideWith(paletteOverride),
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

PatinaOverlayNotifier _testNotifier() =>
    PatinaOverlayNotifier(apiKeyGetter: () => 'test-key', tileZoom: 0);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'while disabled, onCameraIdle fetches nothing and publishes no frame',
    () {
      final fetcher = _ImmediateFetcher();
      final container = _setup(
        points: FakeMapNotifier(),
        fetcher: fetcher,
        notifierFactory: _testNotifier,
      );

      container
          .read(patinaOverlayProvider.notifier)
          .onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);

      expect(fetcher.callCount, 0);
      expect(container.read(patinaOverlayProvider), isNull);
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

    final notifier = container.read(patinaOverlayProvider.notifier);
    notifier.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
    // A far-cell change while still disabled forces a disabled rebuild;
    // the remembered pose must survive it for enable to compose without
    // waiting on a fresh settle.
    points.setFar([
      FarCell(
        cellId: 'a',
        pulse: 0,
        patina: 10,
        friendIds: const [],
        lat: 0,
        lng: 0,
        boundary: Float64List.fromList([0.01, -0.01, 0.01, 0.01, -0.01, 0]),
      ),
    ]);
    container.read(patinaOverlayProvider);
    expect(fetcher.callCount, 0);

    container.read(patinaOverlayEnabledProvider.notifier).set(true);
    container.read(patinaOverlayProvider);
    await notifier.whenIdle();

    expect(container.read(patinaOverlayProvider), isNotNull);
    expect(fetcher.callCount, greaterThan(0));
  });

  test('while enabled, a settle produces a frame', () async {
    final fetcher = _ImmediateFetcher();
    final container = _setup(
      points: FakeMapNotifier(),
      fetcher: fetcher,
      notifierFactory: _testNotifier,
    );
    container.read(patinaOverlayEnabledProvider.notifier).set(true);

    final notifier = container.read(patinaOverlayProvider.notifier);
    notifier.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
    await notifier.whenIdle();

    final frame = container.read(patinaOverlayProvider);
    expect(frame, isNotNull);
    expect(frame!.pngBytes, isNotEmpty);
    expect(fetcher.callCount, 1);
  });

  test(
    'a far-cell change with a known pose recomposes without a new settle, '
    'regardless of settle-skip coverage, reusing the already-decoded tile',
    () async {
      final fetcher = _ImmediateFetcher();
      final points = FakeMapNotifier();
      final container = _setup(
        points: points,
        fetcher: fetcher,
        notifierFactory: _testNotifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final notifier = container.read(patinaOverlayProvider.notifier);

      var publishCount = 0;
      container.listen(patinaOverlayProvider, (prev, next) {
        if (next != null) publishCount++;
      });

      notifier.onCameraIdle(
        _pose1,
        viewportWidthPx: _vw,
        viewportHeightPx: _vh,
      );
      await notifier.whenIdle();
      expect(publishCount, 1);
      expect(fetcher.callCount, 1);

      points.setFar([
        FarCell(
          cellId: 'a',
          pulse: 0,
          patina: 10,
          friendIds: const [],
          lat: 0,
          lng: 0,
          boundary: Float64List.fromList([0.01, -0.01, 0.01, 0.01, -0.01, 0]),
        ),
      ]);
      // A bare ProviderContainer has no widget tree/frame scheduler flushing
      // pending rebuilds — production's `ref.listen` inside map_screen gets
      // that flush from Flutter's own frame callbacks, but a test has to force
      // it with an explicit read.
      container.read(patinaOverlayProvider);
      await notifier.whenIdle();

      expect(publishCount, 2);
      // Same pose, same quad, same tile as the first compose — the decode
      // cache means this recompose never refetches it.
      expect(fetcher.callCount, 1);
    },
  );

  group('decode cache', () {
    const poseA = CameraPosition(target: LatLng(10, 10), zoom: 10);
    const poseB = CameraPosition(target: LatLng(50, 100), zoom: 10);

    test(
      'a settle over a previously-decoded tile reuses it instead of refetching',
      () async {
        final fetcher = _ImmediateFetcher();
        final container = _setup(
          points: FakeMapNotifier(),
          fetcher: fetcher,
          notifierFactory: () => PatinaOverlayNotifier(
            apiKeyGetter: () => 'test-key',
            tileZoom: 2,
            maxDecodedTiles: 2,
          ),
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final n = container.read(patinaOverlayProvider.notifier);

        n.onCameraIdle(poseA, viewportWidthPx: _vw, viewportHeightPx: _vh);
        await n.whenIdle();
        expect(fetcher.callCount, 1);

        n.onCameraIdle(poseB, viewportWidthPx: _vw, viewportHeightPx: _vh);
        await n.whenIdle();
        expect(fetcher.callCount, 2);

        // Back to poseA's tile — both tiles fit under maxDecodedTiles: 2,
        // so this is a cache hit, not a third fetch.
        n.onCameraIdle(poseA, viewportWidthPx: _vw, viewportHeightPx: _vh);
        await n.whenIdle();
        expect(fetcher.callCount, 2);
      },
    );

    test(
      'maxDecodedTiles bounds the cache, evicting the least recently used tile',
      () async {
        final fetcher = _ImmediateFetcher();
        final container = _setup(
          points: FakeMapNotifier(),
          fetcher: fetcher,
          notifierFactory: () => PatinaOverlayNotifier(
            apiKeyGetter: () => 'test-key',
            tileZoom: 2,
            maxDecodedTiles: 1,
          ),
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final n = container.read(patinaOverlayProvider.notifier);

        n.onCameraIdle(poseA, viewportWidthPx: _vw, viewportHeightPx: _vh);
        await n.whenIdle();
        expect(fetcher.callCount, 1);

        // A cache bound of 1 evicts poseA's tile the moment poseB's is cached.
        n.onCameraIdle(poseB, viewportWidthPx: _vw, viewportHeightPx: _vh);
        await n.whenIdle();
        expect(fetcher.callCount, 2);

        // poseA's tile was evicted, so this settle must refetch it.
        n.onCameraIdle(poseA, viewportWidthPx: _vw, viewportHeightPx: _vh);
        await n.whenIdle();
        expect(fetcher.callCount, 3);
      },
    );
  });

  test('disabling after a frame was published clears it', () async {
    final fetcher = _ImmediateFetcher();
    final container = _setup(
      points: FakeMapNotifier(),
      fetcher: fetcher,
      notifierFactory: _testNotifier,
    );
    container.read(patinaOverlayEnabledProvider.notifier).set(true);

    final notifier = container.read(patinaOverlayProvider.notifier);
    notifier.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
    await notifier.whenIdle();
    expect(container.read(patinaOverlayProvider), isNotNull);

    container.read(patinaOverlayEnabledProvider.notifier).set(false);

    expect(container.read(patinaOverlayProvider), isNull);
  });

  group('quad sizing', () {
    // Equator + a literal margin factor distinct from the production
    // default, so this pins the sizing formula itself, not whatever the
    // default happens to be — the default can change without touching this.
    const marginFactor = 1.3;

    PatinaOverlayNotifier notifier() => PatinaOverlayNotifier(
      apiKeyGetter: () => 'test-key',
      tileZoom: 0,
      quadMarginFactor: marginFactor,
      pitchSpanFactorCap: 2.0,
    );

    Future<LatLngQuad> quadFor(
      CameraPosition pose,
      double viewportWidthPx,
      double viewportHeightPx,
    ) async {
      final container = _setup(
        points: FakeMapNotifier(),
        fetcher: _ImmediateFetcher(),
        notifierFactory: notifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);
      n.onCameraIdle(
        pose,
        viewportWidthPx: viewportWidthPx,
        viewportHeightPx: viewportHeightPx,
      );
      await n.whenIdle();
      return container.read(patinaOverlayProvider)!.quad;
    }

    test('half-span encodes the 512-tile constant and the margin factor, '
        'sized off the larger viewport dimension', () async {
      // height (1200) > width (800): the quad must size off 1200, not 800.
      final quad = await quadFor(_pose1, 800, 1200);

      final metresPerLogicalPx =
          kMetresPerPixelEquatorZoom0Tile512 / pow(2, 10);
      final halfSpanMetres = 1200 / 2 * marginFactor * metresPerLogicalPx;
      final dDeg =
          halfSpanMetres / kEarthRadiusMetres * 180 / pi; // cos(0) == 1

      expect(quad.topLeft.latitude, closeTo(dDeg, 1e-6));
      expect(quad.bottomLeft.latitude, closeTo(-dDeg, 1e-6));
      expect(quad.topLeft.longitude, closeTo(-dDeg, 1e-6));
      expect(quad.topRight.longitude, closeTo(dDeg, 1e-6));
    });

    test(
      'swapping which dimension is larger swaps which one sizes the quad',
      () async {
        // width (1600) > height (800) this time.
        final quad = await quadFor(_pose1, 1600, 800);

        final metresPerLogicalPx =
            kMetresPerPixelEquatorZoom0Tile512 / pow(2, 10);
        final halfSpanMetres = 1600 / 2 * marginFactor * metresPerLogicalPx;
        final dDeg = halfSpanMetres / kEarthRadiusMetres * 180 / pi;

        expect(quad.topLeft.latitude, closeTo(dDeg, 1e-6));
        expect(quad.topRight.longitude, closeTo(dDeg, 1e-6));
      },
    );

    test('a pitched pose widens the half-span by 1/cos(tilt)', () async {
      const pitched = CameraPosition(target: LatLng(0, 0), zoom: 10, tilt: 45);
      final quad = await quadFor(pitched, 800, 1200);

      final metresPerLogicalPx =
          kMetresPerPixelEquatorZoom0Tile512 / pow(2, 10);
      final halfSpanMetres =
          1200 /
          2 *
          marginFactor *
          metresPerLogicalPx *
          (1 / cos(45 * pi / 180));
      final dDeg = halfSpanMetres / kEarthRadiusMetres * 180 / pi;

      expect(quad.topLeft.latitude, closeTo(dDeg, 1e-6));
      expect(quad.topRight.longitude, closeTo(dDeg, 1e-6));
    });

    test('the pitch factor clamps at the cap for extreme tilts', () async {
      const steep = CameraPosition(target: LatLng(0, 0), zoom: 10, tilt: 75);
      final quad = await quadFor(steep, 800, 1200);

      // 1/cos(75°) ≈ 3.86 — must clamp to the pinned cap of 2.0.
      final metresPerLogicalPx =
          kMetresPerPixelEquatorZoom0Tile512 / pow(2, 10);
      final halfSpanMetres = 1200 / 2 * marginFactor * metresPerLogicalPx * 2.0;
      final dDeg = halfSpanMetres / kEarthRadiusMetres * 180 / pi;

      expect(quad.topLeft.latitude, closeTo(dDeg, 1e-6));
    });
  });

  group('settle skip', () {
    // Literal tunables distinct from (though numerically matching) the
    // production defaults — pinned explicitly so retuning the defaults
    // can't silently change what this group asserts.
    PatinaOverlayNotifier notifier() => PatinaOverlayNotifier(
      apiKeyGetter: () => 'test-key',
      tileZoom: 0,
      quadMarginFactor: 1.3,
      quadEdgeGuardFraction: 0.15,
      zoomRecomposeDelta: 0.35,
    );

    test(
      'a pan that stays well inside the composed quad does not recompose',
      () async {
        final fetcher = _ImmediateFetcher();
        final container = _setup(
          points: FakeMapNotifier(),
          fetcher: fetcher,
          notifierFactory: notifier,
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final n = container.read(patinaOverlayProvider.notifier);

        n.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
        await n.whenIdle();
        expect(fetcher.callCount, 1);

        // ~0.01° east — well inside the ~0.043° slack this group's pinned
        // margin/guard leave at this viewport/zoom (quad half-span minus
        // guard band minus half the raw viewport).
        const panned = CameraPosition(target: LatLng(0, 0.01), zoom: 10);
        n.onCameraIdle(panned, viewportWidthPx: _vw, viewportHeightPx: _vh);

        expect(fetcher.callCount, 1);
      },
    );

    test('a pan past the quad edge guard recomposes', () async {
      final fetcher = _ImmediateFetcher();
      final container = _setup(
        points: FakeMapNotifier(),
        fetcher: fetcher,
        notifierFactory: notifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      var publishCount = 0;
      container.listen(patinaOverlayProvider, (prev, next) {
        if (next != null) publishCount++;
      });

      n.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
      await n.whenIdle();
      expect(publishCount, 1);

      // ~0.1° east — comfortably past the ~0.043° slack.
      const panned = CameraPosition(target: LatLng(0, 0.1), zoom: 10);
      n.onCameraIdle(panned, viewportWidthPx: _vw, viewportHeightPx: _vh);
      await n.whenIdle();

      // Recompose is proven by a second published frame, not by a second
      // fetch: this pan still lands in the same z0 tile, so the decode
      // cache spares the refetch — see the "decode cache" group.
      expect(publishCount, 2);
    });

    test('a zoom change under the threshold does not recompose', () async {
      final fetcher = _ImmediateFetcher();
      final container = _setup(
        points: FakeMapNotifier(),
        fetcher: fetcher,
        notifierFactory: notifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      n.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
      await n.whenIdle();
      expect(fetcher.callCount, 1);

      const zoomed = CameraPosition(target: LatLng(0, 0), zoom: 10.1);
      n.onCameraIdle(zoomed, viewportWidthPx: _vw, viewportHeightPx: _vh);

      expect(fetcher.callCount, 1);
    });

    test('a zoom change at or past the threshold recomposes', () async {
      final fetcher = _ImmediateFetcher();
      final container = _setup(
        points: FakeMapNotifier(),
        fetcher: fetcher,
        notifierFactory: notifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      var publishCount = 0;
      container.listen(patinaOverlayProvider, (prev, next) {
        if (next != null) publishCount++;
      });

      n.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
      await n.whenIdle();
      expect(publishCount, 1);

      const zoomed = CameraPosition(target: LatLng(0, 0), zoom: 10.5);
      n.onCameraIdle(zoomed, viewportWidthPx: _vw, viewportHeightPx: _vh);
      await n.whenIdle();

      // Same tile as before, so (like the pan case above) the decode cache
      // spares a refetch — the second publish is what proves recompose.
      expect(publishCount, 2);
    });

    test('a failed compose does not claim coverage — the same settle '
        'recomposes instead of skipping', () async {
      final fetcher = _FlakyFetcher();
      final container = _setup(
        points: FakeMapNotifier(),
        fetcher: fetcher,
        notifierFactory: notifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final n = container.read(patinaOverlayProvider.notifier);

      n.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
      await n.whenIdle();
      expect(container.read(patinaOverlayProvider), isNull);

      n.onCameraIdle(_pose1, viewportWidthPx: _vw, viewportHeightPx: _vh);
      await n.whenIdle();

      expect(fetcher.callCount, 2);
      expect(container.read(patinaOverlayProvider), isNotNull);
    });
  });

  group('coalescing', () {
    // tileZoom 2 (unlike the other groups' 0) so these poses land on
    // distinct single tiles: these tests tell triggers apart by whether
    // they fetch, which the decode cache would otherwise mask at zoom 0's
    // single global tile. Offset well clear of any tile boundary — _pose1
    // (0, 0) sits exactly on one at z2, straddling 4 tiles at once.
    const poseA = CameraPosition(target: LatLng(10, 10), zoom: 10);
    const poseB = CameraPosition(target: LatLng(50, 100), zoom: 10);
    const poseC = CameraPosition(target: LatLng(-50, -100), zoom: 10);

    PatinaOverlayNotifier coalescingTestNotifier() =>
        PatinaOverlayNotifier(apiKeyGetter: () => 'test-key', tileZoom: 2);

    test(
      'three rapid settles compose exactly twice — the first immediately '
      'and the third once the first finishes — the middle never fetches',
      () async {
        final fetcher = _GatedFetcher();
        final container = _setup(
          points: FakeMapNotifier(),
          fetcher: fetcher,
          notifierFactory: coalescingTestNotifier,
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final notifier = container.read(patinaOverlayProvider.notifier);

        final published = <PatinaOverlayFrame>[];
        container.listen(patinaOverlayProvider, (prev, next) {
          if (next != null) published.add(next);
        });

        notifier.onCameraIdle(
          poseA,
          viewportWidthPx: _vw,
          viewportHeightPx: _vh,
        );
        notifier.onCameraIdle(
          poseB,
          viewportWidthPx: _vw,
          viewportHeightPx: _vh,
        );
        notifier.onCameraIdle(
          poseC,
          viewportWidthPx: _vw,
          viewportHeightPx: _vh,
        );

        // poseA starts fetching immediately (synchronously, up to its own
        // gate); poseB is coalesced into "pending" without ever fetching —
        // poseC replaces it as the pending trigger before poseB gets a
        // chance to run.
        expect(fetcher.gates, hasLength(1));

        fetcher.gates[0].complete();
        await _waitUntil(() => fetcher.gates.length > 1);
        expect(fetcher.gates, hasLength(2)); // poseC started; poseB never did

        fetcher.gates[1].complete();
        await notifier.whenIdle();

        expect(fetcher.gates, hasLength(2)); // exactly two composes total
        expect(published, hasLength(2));
        final firstCenterLat =
            (published[0].quad.topLeft.latitude +
                published[0].quad.bottomLeft.latitude) /
            2;
        final secondCenterLat =
            (published[1].quad.topLeft.latitude +
                published[1].quad.bottomLeft.latitude) /
            2;
        expect(firstCenterLat, closeTo(poseA.target.latitude, 5));
        expect(secondCenterLat, closeTo(poseC.target.latitude, 5));
      },
    );

    test(
      'whenIdle waits for a queued compose, not just the in-flight one',
      () async {
        final fetcher = _GatedFetcher();
        final container = _setup(
          points: FakeMapNotifier(),
          fetcher: fetcher,
          notifierFactory: coalescingTestNotifier,
        );
        container.read(patinaOverlayEnabledProvider.notifier).set(true);
        final notifier = container.read(patinaOverlayProvider.notifier);

        notifier.onCameraIdle(
          poseA,
          viewportWidthPx: _vw,
          viewportHeightPx: _vh,
        );
        notifier.onCameraIdle(
          poseB,
          viewportWidthPx: _vw,
          viewportHeightPx: _vh,
        ); // coalesced into pending

        var idleResolved = false;
        final idleFuture = notifier.whenIdle().then((_) => idleResolved = true);

        fetcher.gates[0].complete();
        await _waitUntil(() => fetcher.gates.length > 1);
        // The pending run is now in flight but not yet resolved — whenIdle
        // must still be waiting on it, not just on the first compose.
        expect(idleResolved, isFalse);

        fetcher.gates[1].complete();
        await idleFuture;
        expect(idleResolved, isTrue);
      },
    );
  });

  group('style palette', () {
    test('composes on the fallback while the palette is loading, then '
        'recomposes with the loaded colours once it lands', () async {
      final fetcher = _ImmediateFetcher();
      final paletteCompleter = Completer<Map<String, ui.Color>>();
      final container = _setup(
        points: FakeMapNotifier(),
        fetcher: fetcher,
        notifierFactory: _testNotifier,
        paletteOverride: (ref) => paletteCompleter.future,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final notifier = container.read(patinaOverlayProvider.notifier);

      var publishCount = 0;
      container.listen(patinaOverlayProvider, (prev, next) {
        if (next != null) publishCount++;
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

    test('a fetch failure never blocks composing — the fallback is used '
        'immediately and no recompose is forced by the error', () async {
      final fetcher = _ImmediateFetcher();
      final container = _setup(
        points: FakeMapNotifier(),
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

      expect(container.read(patinaOverlayProvider), isNotNull);
      expect(notifier.originals, kDefaultBaseColors);
    });
  });
}
