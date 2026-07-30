import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/camera_viewport_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';

// Extends the real notifier type so overrideWith type-checks, but skips its
// worker/memo machinery — tests drive clustersProvider's fake value directly.
class _FakeClusters extends ClustersNotifier {
  @override
  List<MarkerCluster> build() => [];
  void set(List<MarkerCluster> v) => state = v;
}

// Pins cameraViewportProvider to a fixed value for the life of the container,
// rather than the real notifier's null-until-idle build.
class _FixedCameraViewport extends CameraViewportNotifier {
  _FixedCameraViewport(this._bounds);
  final ViewportBounds? _bounds;
  @override
  ViewportBounds? build() => _bounds;
}

// The strict-viewport counterpart of _FixedCameraViewport.
class _FixedStrictViewport extends CameraStrictViewportNotifier {
  _FixedStrictViewport(this._bounds);
  final ViewportBounds? _bounds;
  @override
  ViewportBounds? build() => _bounds;
}

MarkerCluster _cluster(
  String id, {
  int count = 1,
  ({double lat, double lng}) centroid = const (lat: 0, lng: 0),
}) => MarkerCluster(
  seed: NearPoint(
    id: id,
    lat: 0,
    lng: 0,
    score: 0,
    publishedAt: DateTime.utc(2026, 1, 1),
    visibility: Visibility.public,
    isFriend: false,
    isOwn: false,
    postType: PostType.textOnly,
  ),
  count: count,
  radiusMetres: 100,
  spread: 0,
  memberIds: [id],
  hull: const [],
  centroid: centroid,
);

void main() {
  test('reflects clustersProvider when under budget and no viewport yet', () {
    final fakeClusters = _FakeClusters();
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(budget: 5, stickinessMargin: 1),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
    container.listen(
      previewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    fakeClusters.set([_cluster('a'), _cluster('b')]);

    final selection = container.read(previewSelectionProvider);
    expect(
      selection.selected.map((c) => c.seed.id),
      unorderedEquals(['a', 'b']),
    );
  });

  test('culls to the current viewport before selecting', () {
    final fakeClusters = _FakeClusters();
    const bounds = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        cameraViewportProvider.overrideWith(() => _FixedCameraViewport(bounds)),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(budget: 5, stickinessMargin: 1),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
    container.listen(
      previewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    fakeClusters.set([
      _cluster('in', centroid: const (lat: 5, lng: 5)),
      _cluster('out', centroid: const (lat: 50, lng: 50)),
    ]);

    final selection = container.read(previewSelectionProvider);
    expect(selection.selected.map((c) => c.seed.id), ['in']);
  });

  test('without tier wiring, pad-zone and on-screen clusters rank by count '
      'alone', () {
    final fakeClusters = _FakeClusters();
    const padded = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);
    const strict = (minLat: 4.0, maxLat: 6.0, minLng: 4.0, maxLng: 6.0);
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        cameraViewportProvider.overrideWith(() => _FixedCameraViewport(padded)),
        cameraStrictViewportProvider.overrideWith(
          () => _FixedStrictViewport(strict),
        ),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(budget: 1, stickinessMargin: 1),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
    container.listen(
      previewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    // Only 'vis' sits inside the strict bounds; nothing turns that into a
    // tier, so the higher count must win.
    fakeClusters.set([
      _cluster('pad', count: 9, centroid: const (lat: 1, lng: 1)),
      _cluster('vis', count: 2, centroid: const (lat: 5, lng: 5)),
    ]);

    final selection = container.read(previewSelectionProvider);
    expect(selection.selected.map((c) => c.seed.id), ['pad']);
  });

  test('slot stickiness persists across a reactive reselection', () {
    final fakeClusters = _FakeClusters();
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(budget: 1, stickinessMargin: 1),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
    container.listen(
      previewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    fakeClusters.set([_cluster('incumbent', count: 5)]);
    final first = container.read(previewSelectionProvider);
    expect(first.selected.map((c) => c.seed.id), ['incumbent']);

    // A marginal newcomer (deficit 1) shouldn't unseat the incumbent across
    // this reactive rebuild — proves the notifier fed its own prior slots
    // back into selectPreviewSlots rather than recomputing from scratch.
    fakeClusters.set([
      _cluster('incumbent', count: 5),
      _cluster('newcomer', count: 6),
    ]);
    final second = container.read(previewSelectionProvider);
    expect(second.selected.map((c) => c.seed.id), ['incumbent']);
  });
}
