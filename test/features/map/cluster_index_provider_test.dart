import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/models/post_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/cluster_index_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/features/map/detail_points_provider.dart';

// ── Fake notifier ─────────────────────────────────────────────────────────────

class FakeDetailPointsNotifier extends DetailPointsNotifier {
  @override
  DetailPointsState build() => DetailPointsState.initial();
  void set(DetailPointsState s) => state = s;
}

// ── Helpers ───────────────────────────────────────────────────────────────────

Position _pos(double lat, double lng) => Position(
      latitude: lat,
      longitude: lng,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

PostPoint _point({
  required String id,
  double lat = 51.5,
  double lng = -0.1,
  int score = 0,
}) =>
    PostPoint(
      id: id,
      lat: lat,
      lng: lng,
      cell: 'cell1',
      score: score,
      publishedAt: DateTime.utc(2026, 1, 1),
      visibility: Visibility.public,
      isFriend: false,
      isOwn: false,
      postType: PostType.textOnly,
    );

const _testBin = kMinZoomBin;

({ProviderContainer container, FakeDetailPointsNotifier points}) _setup() {
  final fake = FakeDetailPointsNotifier();
  final container = ProviderContainer(
    overrides: [detailPointsProvider.overrideWith(() => fake)],
  );
  addTearDown(container.dispose);
  container.read(detailPointsProvider); // initialise
  return (container: container, points: fake);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  group('clusterIndexProvider', () {
    test('months filter change does not rebuild the index or recompute clusters', () {
      final (:container, :points) = _setup();
      container.listen(clustersProvider(_testBin), (_, _) {}, fireImmediately: true);

      points.set(DetailPointsState(
        points: [_point(id: 'p1')],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      var clusterFires = 0;
      container.listen(
        clustersProvider(_testBin),
        (_, _) => clusterFires++,
        fireImmediately: false,
      );

      container.read(filterProvider.notifier).setMonths([1, 2, 3]);

      expect(clusterFires, 0);
    });

    test('score refresh with same positions returns the identical index instance', () {
      final (:container, :points) = _setup();
      container.listen(clusterIndexProvider, (_, _) {}, fireImmediately: true);

      points.set(DetailPointsState(
        points: [_point(id: 'p1', score: 1), _point(id: 'p2', score: 2)],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      // Assert identity on .tree, not the record: record identity is
      // unspecified by the Dart spec (boxing), while KdTree is a class with
      // stable identity — and tree reuse is the contract being proven.
      final treeBefore = container.read(clusterIndexProvider)!.tree;

      // Same ids, same lat/lng — only scores differ (simulated refreshScores).
      points.set(DetailPointsState(
        points: [_point(id: 'p1', score: 99), _point(id: 'p2', score: 2)],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      final treeAfter = container.read(clusterIndexProvider)!.tree;
      expect(identical(treeBefore, treeAfter), isTrue);
    });

    test('new list with a moved point rebuilds the index', () {
      final (:container, :points) = _setup();
      container.listen(clusterIndexProvider, (_, _) {}, fireImmediately: true);

      points.set(DetailPointsState(
        points: [_point(id: 'p1', lat: 51.5, lng: -0.1)],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      final treeBefore = container.read(clusterIndexProvider)!.tree;

      points.set(DetailPointsState(
        points: [_point(id: 'p1', lat: 51.501, lng: -0.1)], // position changed
        lastFetchPosition: _pos(51.501, -0.1),
        isLoading: false,
      ));

      final treeAfter = container.read(clusterIndexProvider)!.tree;
      expect(identical(treeBefore, treeAfter), isFalse);
    });

    test('two different bins share the same index (built once per point-set change)', () {
      final (:container, :points) = _setup();
      container.listen(clustersProvider(kMinZoomBin), (_, _) {}, fireImmediately: true);
      container.listen(clustersProvider(kMinZoomBin + 1), (_, _) {}, fireImmediately: true);

      var indexFires = 0;
      container.listen(
        clusterIndexProvider,
        (_, _) => indexFires++,
        fireImmediately: false,
      );

      points.set(DetailPointsState(
        points: [_point(id: 'p1')],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      // Read both bins — neither should trigger an additional index build.
      container.read(clustersProvider(kMinZoomBin));
      container.read(clustersProvider(kMinZoomBin + 1));

      expect(indexFires, 1); // one build for the point-set change, shared by both bins
    });
  });
}
