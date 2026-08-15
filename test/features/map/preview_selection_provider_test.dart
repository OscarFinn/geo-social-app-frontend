import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/camera_projection.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/engines/mercator.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/camera_viewport_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';
import 'package:geo_social/features/map/settled_camera_pose_provider.dart';
import 'package:geo_social/features/map/view_quad_provider.dart';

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

// Pins settledCameraPoseProvider to a fixed pose, rather than the real
// notifier's null-until-settle build.
class _FixedSettledCameraPose extends SettledCameraPoseNotifier {
  _FixedSettledCameraPose(this._pose);
  final SettledCameraPose _pose;
  @override
  SettledCameraPose? build() => _pose;
}

// Pins viewQuadProvider to a fixed set of corner pairs, rather than the real
// notifier's null-until-settle build.
class _FixedViewQuad extends ViewQuadNotifier {
  _FixedViewQuad(this._pairs);
  final List<CornerPair>? _pairs;
  @override
  List<CornerPair>? build() => _pairs;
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

CornerPair _cornerFromLatLng(double lat, double lng) => (
  ground: (mx: mercatorXFraction(lng), my: mercatorYFraction(lat)),
  screen: (sx: 0.0, sy: 0.0),
);

// A plain overhead (no bearing, no pitch) view quad over the given lat/lng
// box, in the Z order a settle capture produces (TL, TR, BL, BR).
List<CornerPair> _axisAlignedQuad({
  required double minLat,
  required double maxLat,
  required double minLng,
  required double maxLng,
}) => [
  _cornerFromLatLng(maxLat, minLng),
  _cornerFromLatLng(maxLat, maxLng),
  _cornerFromLatLng(minLat, minLng),
  _cornerFromLatLng(minLat, maxLng),
];

CornerPair _groundCorner(double mx, double my) => (
  ground: (mx: mx, my: my),
  screen: (sx: 0.0, sy: 0.0),
);

({double lat, double lng}) _latLngAt(double mx, double my) => (
  lat: latDegFromMercatorYFraction(my),
  lng: lngDegFromMercatorXFraction(mx),
);

CameraProjection _projectionFor(SettledCameraPose pose) => CameraProjection(
  targetLat: pose.targetLat,
  targetLng: pose.targetLng,
  zoom: pose.zoom,
  bearingDegrees: pose.bearingDegrees,
  tiltDegrees: pose.tiltDegrees,
  viewportWidth: pose.viewportWidth,
  viewportHeight: pose.viewportHeight,
  insetTop: pose.insetTop,
  insetBottom: pose.insetBottom,
  insetLeft: pose.insetLeft,
  insetRight: pose.insetRight,
);

void main() {
  test('reflects clustersProvider when under budget and no viewport yet', () {
    final fakeClusters = _FakeClusters();
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(
            budget: 5,
            stickinessMargin: 1,
            candidacyQuadPaddingFactor: 1.5,
            candidacyQuadMaxTiltDegrees: 60.0,
          ),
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
      selection.map((c) => c.seed.id),
      unorderedEquals(['a', 'b']),
    );
  });

  test('culls to the current view quad before selecting', () {
    final fakeClusters = _FakeClusters();
    final quad = _axisAlignedQuad(
      minLat: 0,
      maxLat: 10,
      minLng: 0,
      maxLng: 10,
    );
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        viewQuadProvider.overrideWith(() => _FixedViewQuad(quad)),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(
            budget: 5,
            stickinessMargin: 1,
            candidacyQuadPaddingFactor: 1.5,
            candidacyQuadMaxTiltDegrees: 60.0,
          ),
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
    expect(selection.map((c) => c.seed.id), ['in']);
  });

  test(
    'falls back to the padded lat/lng viewport before the first quad settle',
    () {
      final fakeClusters = _FakeClusters();
      const bounds = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);
      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          cameraViewportProvider.overrideWith(
            () => _FixedCameraViewport(bounds),
          ),
          previewSelectionProvider.overrideWith(
            () => PreviewSelectionNotifier(
              budget: 5,
              stickinessMargin: 1,
              candidacyQuadPaddingFactor: 1.5,
              candidacyQuadMaxTiltDegrees: 60.0,
            ),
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

      // viewQuadProvider is left at its real, null-until-settle build — no
      // override above — so startup falls back to the viewport cull.
      fakeClusters.set([
        _cluster('in', centroid: const (lat: 5, lng: 5)),
        _cluster('out', centroid: const (lat: 50, lng: 50)),
      ]);

      final selection = container.read(previewSelectionProvider);
      expect(selection.map((c) => c.seed.id), ['in']);
    },
  );

  test(
    'excludes a cluster in the AABB-but-outside-quad side wedge under a '
    'rotated pose',
    () {
      final fakeClusters = _FakeClusters();
      // A diamond stands in for a bearing-rotated camera view: its own
      // bounding box is much larger than the quad itself, so a naive lat/lng
      // box cull would admit ground the camera could never actually see.
      final pairs = [
        _groundCorner(0.5, 0.4), // N — far
        _groundCorner(0.6, 0.5), // E — far
        _groundCorner(0.4, 0.5), // W — near
        _groundCorner(0.5, 0.6), // S — near
      ];
      // Pinned at max tilt so the far edge stays unpadded, matching the
      // near-only construction this case is about — the far-edge ramp
      // itself is view_quad_test.dart's job.
      const pose = (
        targetLat: 0.0,
        targetLng: 0.0,
        zoom: 10.0,
        bearingDegrees: 0.0,
        tiltDegrees: 60.0,
        viewportWidth: 400.0,
        viewportHeight: 800.0,
        insetTop: 0.0,
        insetBottom: 0.0,
        insetLeft: 0.0,
        insetRight: 0.0,
      );
      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          viewQuadProvider.overrideWith(() => _FixedViewQuad(pairs)),
          settledCameraPoseProvider.overrideWith(
            () => _FixedSettledCameraPose(pose),
          ),
          previewSelectionProvider.overrideWith(
            () => PreviewSelectionNotifier(
              budget: 5,
              stickinessMargin: 1,
              candidacyQuadPaddingFactor: 1.5,
              candidacyQuadMaxTiltDegrees: 60.0,
            ),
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
        _cluster('centre', centroid: _latLngAt(0.5, 0.5)),
        // Inside the quad's own bounding box (mx, my both in [0.4, 0.6]) but
        // outside the diamond, near the untouched far corner — outside the
        // padded quad at max tilt, since the far edge is pinned there.
        _cluster('wedge', centroid: _latLngAt(0.55, 0.42)),
      ]);

      final selection = container.read(previewSelectionProvider);
      expect(selection.map((c) => c.seed.id), ['centre']);
    },
  );

  test('tiers rank an on-screen cluster above a higher-count pad-zone one', () {
    final fakeClusters = _FakeClusters();
    final quad = _axisAlignedQuad(
      minLat: 0,
      maxLat: 10,
      minLng: 0,
      maxLng: 10,
    );
    // Camera target sits exactly on 'vis', so its frame projects to screen
    // centre — squarely inside the default priority window. 'pad' sits 4
    // degrees south, which at zoom 10 alone projects thousands of pixels
    // past the window's bottom edge of a 400x800 viewport — the vertical
    // excursion classification now reads exclusively, regardless of the
    // matching longitude offset's horizontal push.
    const pose = (
      targetLat: 5.0,
      targetLng: 5.0,
      zoom: 10.0,
      bearingDegrees: 0.0,
      tiltDegrees: 0.0,
      viewportWidth: 400.0,
      viewportHeight: 800.0,
      insetTop: 0.0,
      insetBottom: 0.0,
      insetLeft: 0.0,
      insetRight: 0.0,
    );
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        viewQuadProvider.overrideWith(() => _FixedViewQuad(quad)),
        settledCameraPoseProvider.overrideWith(
          () => _FixedSettledCameraPose(pose),
        ),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(
            budget: 1,
            stickinessMargin: 1,
            candidacyQuadPaddingFactor: 1.5,
            candidacyQuadMaxTiltDegrees: 60.0,
          ),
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
      _cluster('pad', count: 9, centroid: const (lat: 1, lng: 1)),
      _cluster('vis', count: 2, centroid: const (lat: 5, lng: 5)),
    ]);

    final selection = container.read(previewSelectionProvider);
    expect(selection.map((c) => c.seed.id), ['vis']);
  });

  test('a null pose passes no tiers, so a higher-count candidate wins '
      'regardless of screen position', () {
    final fakeClusters = _FakeClusters();
    final quad = _axisAlignedQuad(
      minLat: 0,
      maxLat: 10,
      minLng: 0,
      maxLng: 10,
    );
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        viewQuadProvider.overrideWith(() => _FixedViewQuad(quad)),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(
            budget: 1,
            stickinessMargin: 1,
            candidacyQuadPaddingFactor: 1.5,
            candidacyQuadMaxTiltDegrees: 60.0,
          ),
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

    // settledCameraPoseProvider is left at its real, null-until-settle
    // build — no override above.
    fakeClusters.set([
      _cluster('pad', count: 9, centroid: const (lat: 1, lng: 1)),
      _cluster('vis', count: 2, centroid: const (lat: 5, lng: 5)),
    ]);

    final selection = container.read(previewSelectionProvider);
    expect(selection.map((c) => c.seed.id), ['pad']);
  });

  test('incumbency stickiness persists across a reactive reselection', () {
    final fakeClusters = _FakeClusters();
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(
            budget: 1,
            stickinessMargin: 1,
            candidacyQuadPaddingFactor: 1.5,
            candidacyQuadMaxTiltDegrees: 60.0,
          ),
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
    expect(first.map((c) => c.seed.id), ['incumbent']);

    // A marginal newcomer (deficit 1) shouldn't unseat the incumbent across
    // this reactive rebuild — proves the notifier fed its own prior selection
    // back in as incumbents rather than recomputing from scratch.
    fakeClusters.set([
      _cluster('incumbent', count: 5),
      _cluster('newcomer', count: 6),
    ]);
    final second = container.read(previewSelectionProvider);
    expect(second.map((c) => c.seed.id), ['incumbent']);
  });

  group('spacing', () {
    // Same pose, only tiltDegrees differs — the high-tilt one drives the
    // far-field pile, the low-tilt one is the flat-camera control.
    const highTilt = (
      targetLat: 0.0,
      targetLng: 0.0,
      zoom: 10.0,
      bearingDegrees: 0.0,
      tiltDegrees: kSpacingMinTiltDegrees + 5.0,
      viewportWidth: 400.0,
      viewportHeight: 800.0,
      insetTop: 0.0,
      insetBottom: 0.0,
      insetLeft: 0.0,
      insetRight: 0.0,
    );
    const lowTilt = (
      targetLat: 0.0,
      targetLng: 0.0,
      zoom: 10.0,
      bearingDegrees: 0.0,
      tiltDegrees: 0.0,
      viewportWidth: 400.0,
      viewportHeight: 800.0,
      insetTop: 0.0,
      insetBottom: 0.0,
      insetLeft: 0.0,
      insetRight: 0.0,
    );

    // The exact screen point (200, 100) sits in the far-field band (top 45%
    // of an 800px viewport is y <= 360); its ground coordinate, shared by
    // both candidates below, is what makes their drawn frames land on
    // exactly the same rect.
    final farPoint = _projectionFor(highTilt).unproject(200, 100)!;

    ProviderContainer buildContainer(
      _FakeClusters fakeClusters,
      SettledCameraPose pose,
    ) => ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        settledCameraPoseProvider.overrideWith(
          () => _FixedSettledCameraPose(pose),
        ),
        previewSelectionProvider.overrideWith(
          () => PreviewSelectionNotifier(
            budget: 5,
            stickinessMargin: 1,
            candidacyQuadPaddingFactor: 1.5,
            candidacyQuadMaxTiltDegrees: 60.0,
          ),
        ),
      ],
    );

    test('a far, high-tilt overlapping pile thins to one card', () {
      final fakeClusters = _FakeClusters();
      final container = buildContainer(fakeClusters, highTilt);
      addTearDown(container.dispose);
      container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
      container.listen(
        previewSelectionProvider,
        (_, _) {},
        fireImmediately: true,
      );

      // viewQuadProvider and cameraViewportProvider are left at their real,
      // null-until-settle builds, so candidacy passes every cluster through
      // and the pile-up is entirely the spacing filter's doing.
      fakeClusters.set([
        _cluster('p1', centroid: (lat: farPoint.lat, lng: farPoint.lng)),
        _cluster('p2', centroid: (lat: farPoint.lat, lng: farPoint.lng)),
      ]);

      final selection = container.read(previewSelectionProvider);
      expect(selection.map((c) => c.seed.id), ['p1']);
    });

    test(
      'the same overlapping pile is untouched under a flat camera',
      () {
        final fakeClusters = _FakeClusters();
        final container = buildContainer(fakeClusters, lowTilt);
        addTearDown(container.dispose);
        container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
        container.listen(
          previewSelectionProvider,
          (_, _) {},
          fireImmediately: true,
        );

        fakeClusters.set([
          _cluster('p1', centroid: (lat: farPoint.lat, lng: farPoint.lng)),
          _cluster('p2', centroid: (lat: farPoint.lat, lng: farPoint.lng)),
        ]);

        final selection = container.read(previewSelectionProvider);
        expect(
          selection.map((c) => c.seed.id),
          unorderedEquals(['p1', 'p2']),
        );
      },
    );
  });
}
