import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/patina_overlay_provider.dart';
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
const _pose2 = CameraPosition(target: LatLng(40, 40), zoom: 10);

ProviderContainer _setup({
  required FakeMapNotifier points,
  required PatinaTileFetcher fetcher,
  PatinaOverlayNotifier Function()? notifierFactory,
}) {
  final container = ProviderContainer(
    overrides: [
      mapDataProvider.overrideWith(() => points),
      patinaTileFetcherProvider.overrideWithValue(fetcher),
      if (notifierFactory != null)
        patinaOverlayProvider.overrideWith(notifierFactory),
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

      container.read(patinaOverlayProvider.notifier).onCameraIdle(_pose1);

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
    notifier.onCameraIdle(_pose1);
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
    notifier.onCameraIdle(_pose1);
    await notifier.whenIdle();

    final frame = container.read(patinaOverlayProvider);
    expect(frame, isNotNull);
    expect(frame!.pngBytes, isNotEmpty);
    expect(fetcher.callCount, 1);
  });

  test(
    'a far-cell change with a known pose recomposes without a new settle',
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
      notifier.onCameraIdle(_pose1);
      await notifier.whenIdle();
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

      expect(fetcher.callCount, 2);
    },
  );

  test('disabling after a frame was published clears it', () async {
    final fetcher = _ImmediateFetcher();
    final container = _setup(
      points: FakeMapNotifier(),
      fetcher: fetcher,
      notifierFactory: _testNotifier,
    );
    container.read(patinaOverlayEnabledProvider.notifier).set(true);

    final notifier = container.read(patinaOverlayProvider.notifier);
    notifier.onCameraIdle(_pose1);
    await notifier.whenIdle();
    expect(container.read(patinaOverlayProvider), isNotNull);

    container.read(patinaOverlayEnabledProvider.notifier).set(false);

    expect(container.read(patinaOverlayProvider), isNull);
  });

  test(
    'a superseding settle drops the stale compose, keeping the newer frame',
    () async {
      final fetcher = _GatedFetcher();
      final container = _setup(
        points: FakeMapNotifier(),
        fetcher: fetcher,
        notifierFactory: _testNotifier,
      );
      container.read(patinaOverlayEnabledProvider.notifier).set(true);
      final notifier = container.read(patinaOverlayProvider.notifier);

      final published = <PatinaOverlayFrame>[];
      container.listen(patinaOverlayProvider, (prev, next) {
        if (next != null) published.add(next);
      });

      notifier.onCameraIdle(_pose1);
      notifier.onCameraIdle(_pose2);
      expect(fetcher.gates, hasLength(2));

      // Resolve the newer settle first, then the stale one — the stale
      // one must not overwrite the newer result once it lands.
      fetcher.gates[1].complete();
      fetcher.gates[0].complete();
      await notifier.whenIdle();

      expect(published, hasLength(1));
      final quad = published.single.quad;
      final centerLat = (quad.topLeft.latitude + quad.bottomLeft.latitude) / 2;
      expect(centerLat, closeTo(_pose2.target.latitude, 5));
    },
  );
}
