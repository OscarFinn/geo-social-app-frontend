import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/engines/mercator.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/camera_live_provider.dart';
import 'package:geo_social/features/map/camera_settled_provider.dart';
import 'package:geo_social/features/map/camera_viewport_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';

import '../../support/synthetic_camera.dart';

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

// Pins cameraLiveProvider's pose and/or quad to fixed values, rather than the
// real notifier's null-until-first-write build. Either half left unset stays
// null, matching leaving the old separate provider un-overridden.
class _FixedCameraLive extends CameraLiveNotifier {
  _FixedCameraLive({this.pose, this.quad});
  final SettledCameraPose? pose;
  final List<CornerPair>? quad;
  @override
  CameraLive build() => (pose: pose, quad: quad);
}

MarkerCluster _cluster(
  String id, {
  int count = 1,
  ({double lat, double lng}) centroid = const (lat: 0, lng: 0),
}) => MarkerCluster(
  leader: NearPoint(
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

CornerPair _cornerFromLatLng(double lat, double lng, double sx, double sy) => (
  ground: (mx: mercatorXFraction(lng), my: mercatorYFraction(lat)),
  screen: (sx: sx, sy: sy),
);

// A plain overhead (no bearing, no pitch) view quad over the given lat/lng
// box, in the Z order a settle capture produces (TL, TR, BL, BR), paired
// against the real screen rectangle every pose fixture below uses (400x800)
// -- distinct screen corners are what a `GroundToScreen` fit needs; every
// caller here either only culls by the ground half (screen unread) or
// shares that same viewport, so one fixed pair works for all of them.
List<CornerPair> _axisAlignedQuad({
  required double minLat,
  required double maxLat,
  required double minLng,
  required double maxLng,
  double width = 400,
  double height = 800,
}) => [
  _cornerFromLatLng(maxLat, minLng, 0, 0),
  _cornerFromLatLng(maxLat, maxLng, width, 0),
  _cornerFromLatLng(minLat, minLng, 0, height),
  _cornerFromLatLng(minLat, maxLng, width, height),
];

CornerPair _groundCorner(double mx, double my) =>
    (ground: (mx: mx, my: my), screen: (sx: 0.0, sy: 0.0));

({double lat, double lng}) _latLngAt(double mx, double my) => (
  lat: latDegFromMercatorYFraction(my),
  lng: lngDegFromMercatorXFraction(mx),
);

/// A stand-in field of view for [_quadForPose]'s synthetic camera -- fed in
/// once and never read back, so which arbitrary value it carries is exactly
/// the point (the fit holds no camera constant to recover it from).
const _kQuadFovDeg = 50.0;

/// The view quad a real settle would have captured for [pose] -- a
/// synthetic pinhole camera at its target/bearing/tilt over its own
/// viewport, scaled by [pose.zoom] the same way the renderer's own world
/// pixels are (`512 * 2^zoom`) so a fixture's zoom carries the ground
/// footprint its own numbers were chosen against, same as production.
List<CornerPair> _quadForPose(SettledCameraPose pose) {
  final worldSize = 512.0 * math.pow(2.0, pose.zoom);
  final halfFovRad = _kQuadFovDeg * math.pi / 360.0;
  final height = pose.viewportHeight / (2 * math.tan(halfFovRad)) / worldSize;
  return SyntheticCamera(
    groundX: mercatorXFraction(pose.targetLng),
    groundY: mercatorYFraction(pose.targetLat),
    height: height,
    pitchDeg: pose.tiltDegrees,
    bearingDeg: pose.bearingDegrees,
    fovDeg: _kQuadFovDeg,
    screenW: pose.viewportWidth,
    screenH: pose.viewportHeight,
  ).cornerPairs();
}

void main() {
  test('reflects clustersProvider when under budget and no viewport yet', () {
    final fakeClusters = _FakeClusters();
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        clusterPreviewSelectionProvider.overrideWith(
          () => ClusterPreviewSelectionNotifier(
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
      clusterPreviewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    fakeClusters.set([_cluster('a'), _cluster('b')]);

    final selection = container.read(clusterPreviewSelectionProvider);
    expect(selection.map((c) => c.leader.id), unorderedEquals(['a', 'b']));
  });

  test('culls to the current view quad before selecting', () {
    final fakeClusters = _FakeClusters();
    final quad = _axisAlignedQuad(minLat: 0, maxLat: 10, minLng: 0, maxLng: 10);
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        cameraLiveProvider.overrideWith(() => _FixedCameraLive(quad: quad)),
        clusterPreviewSelectionProvider.overrideWith(
          () => ClusterPreviewSelectionNotifier(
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
      clusterPreviewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    fakeClusters.set([
      _cluster('in', centroid: const (lat: 5, lng: 5)),
      _cluster('out', centroid: const (lat: 50, lng: 50)),
    ]);

    final selection = container.read(clusterPreviewSelectionProvider);
    expect(selection.map((c) => c.leader.id), ['in']);
  });

  test(
    'falls back to the padded lat/lng viewport before the first quad publish',
    () {
      final fakeClusters = _FakeClusters();
      const bounds = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);
      final container = ProviderContainer(
        overrides: [
          clustersProvider.overrideWith(() => fakeClusters),
          cameraViewportProvider.overrideWith(
            () => _FixedCameraViewport(bounds),
          ),
          clusterPreviewSelectionProvider.overrideWith(
            () => ClusterPreviewSelectionNotifier(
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
        clusterPreviewSelectionProvider,
        (_, _) {},
        fireImmediately: true,
      );

      // cameraLiveProvider is left at its real, null-until-write build —
      // no override above — so startup falls back to the viewport cull.
      fakeClusters.set([
        _cluster('in', centroid: const (lat: 5, lng: 5)),
        _cluster('out', centroid: const (lat: 50, lng: 50)),
      ]);

      final selection = container.read(clusterPreviewSelectionProvider);
      expect(selection.map((c) => c.leader.id), ['in']);
    },
  );

  test('excludes a cluster in the AABB-but-outside-quad side wedge under a '
      'rotated pose', () {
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
        cameraLiveProvider.overrideWith(
          () => _FixedCameraLive(quad: pairs, pose: pose),
        ),
        clusterPreviewSelectionProvider.overrideWith(
          () => ClusterPreviewSelectionNotifier(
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
      clusterPreviewSelectionProvider,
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

    final selection = container.read(clusterPreviewSelectionProvider);
    expect(selection.map((c) => c.leader.id), ['centre']);
  });

  test('tiers rank an on-screen cluster above a higher-count pad-zone one', () {
    final fakeClusters = _FakeClusters();
    final quad = _axisAlignedQuad(minLat: 0, maxLat: 10, minLng: 0, maxLng: 10);
    // Camera target sits exactly on 'vis', so its frame projects to screen
    // centre — squarely inside the default priority window. 'pad' sits near
    // the quad's own near edge, comfortably past the window's bottom edge
    // of a 400x800 viewport — the vertical excursion classification now
    // reads exclusively, regardless of the matching longitude offset's
    // horizontal push.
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
        cameraLiveProvider.overrideWith(
          () => _FixedCameraLive(quad: quad, pose: pose),
        ),
        clusterPreviewSelectionProvider.overrideWith(
          () => ClusterPreviewSelectionNotifier(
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
      clusterPreviewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    fakeClusters.set([
      _cluster('pad', count: 9, centroid: const (lat: 0.2, lng: 1)),
      _cluster('vis', count: 2, centroid: const (lat: 5, lng: 5)),
    ]);

    final selection = container.read(clusterPreviewSelectionProvider);
    expect(selection.map((c) => c.leader.id), ['vis']);
  });

  test('a null pose passes no tiers, so a higher-count candidate wins '
      'regardless of screen position', () {
    final fakeClusters = _FakeClusters();
    final quad = _axisAlignedQuad(minLat: 0, maxLat: 10, minLng: 0, maxLng: 10);
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        cameraLiveProvider.overrideWith(() => _FixedCameraLive(quad: quad)),
        clusterPreviewSelectionProvider.overrideWith(
          () => ClusterPreviewSelectionNotifier(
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
      clusterPreviewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    // cameraLiveProvider's pose is left null (only quad is overridden
    // above) — the real, null-until-settle default for pose.
    fakeClusters.set([
      _cluster('pad', count: 9, centroid: const (lat: 1, lng: 1)),
      _cluster('vis', count: 2, centroid: const (lat: 5, lng: 5)),
    ]);

    final selection = container.read(clusterPreviewSelectionProvider);
    expect(selection.map((c) => c.leader.id), ['pad']);
  });

  test('incumbency stickiness persists across a reactive reselection', () {
    final fakeClusters = _FakeClusters();
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        clusterPreviewSelectionProvider.overrideWith(
          () => ClusterPreviewSelectionNotifier(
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
      clusterPreviewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    fakeClusters.set([_cluster('incumbent', count: 5)]);
    final first = container.read(clusterPreviewSelectionProvider);
    expect(first.map((c) => c.leader.id), ['incumbent']);

    // A marginal newcomer (deficit 1) shouldn't unseat the incumbent across
    // this reactive rebuild — proves the notifier fed its own prior selection
    // back in as incumbents rather than recomputing from scratch.
    fakeClusters.set([
      _cluster('incumbent', count: 5),
      _cluster('newcomer', count: 6),
    ]);
    final second = container.read(clusterPreviewSelectionProvider);
    expect(second.map((c) => c.leader.id), ['incumbent']);
  });

  test('a mid-move publish re-derives the selection with nothing settled', () {
    final fakeClusters = _FakeClusters();
    final container = ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        clusterPreviewSelectionProvider.overrideWith(
          () => ClusterPreviewSelectionNotifier(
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
      clusterPreviewSelectionProvider,
      (_, _) {},
      fireImmediately: true,
    );

    fakeClusters.set([
      _cluster('near', centroid: const (lat: 5, lng: 5)),
      _cluster('far', centroid: const (lat: 5, lng: 25)),
    ]);
    // No camera has published anything yet, so candidacy admits both.
    expect(
      container.read(clusterPreviewSelectionProvider).map((c) => c.leader.id),
      unorderedEquals(['near', 'far']),
    );

    // Exactly what map_camera_driver.dart writes when the live quad escapes
    // the gate's margin mid-gesture — no settle behind it.
    container.read(cameraLiveProvider.notifier).update(const (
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
    ), quad: _axisAlignedQuad(minLat: 0, maxLat: 10, minLng: 0, maxLng: 10));

    expect(
      container.read(clusterPreviewSelectionProvider).map((c) => c.leader.id),
      ['near'],
    );
    expect(
      container.read(cameraSettledProvider).pose,
      isNull,
      reason: 'the settle channel must not be what drove this',
    );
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
    final farPointGround = GroundToScreen.fromPairs(
      _quadForPose(highTilt),
    )!.unproject(200, 100)!;
    final farPoint = (
      lat: latDegFromMercatorYFraction(farPointGround.my),
      lng: lngDegFromMercatorXFraction(farPointGround.mx),
    );

    ProviderContainer buildContainer(
      _FakeClusters fakeClusters,
      SettledCameraPose pose,
    ) => ProviderContainer(
      overrides: [
        clustersProvider.overrideWith(() => fakeClusters),
        cameraLiveProvider.overrideWith(
          () => _FixedCameraLive(pose: pose, quad: _quadForPose(pose)),
        ),
        clusterPreviewSelectionProvider.overrideWith(
          () => ClusterPreviewSelectionNotifier(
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
        clusterPreviewSelectionProvider,
        (_, _) {},
        fireImmediately: true,
      );

      // Both candidates share one ground point already comfortably inside
      // the (padded) candidacy quad, so neither is culled there -- the
      // pile-up below is entirely the spacing filter's doing.
      fakeClusters.set([
        _cluster('p1', centroid: (lat: farPoint.lat, lng: farPoint.lng)),
        _cluster('p2', centroid: (lat: farPoint.lat, lng: farPoint.lng)),
      ]);

      final selection = container.read(clusterPreviewSelectionProvider);
      expect(selection.map((c) => c.leader.id), ['p1']);
    });

    test('the same overlapping pile is untouched under a flat camera', () {
      final fakeClusters = _FakeClusters();
      final container = buildContainer(fakeClusters, lowTilt);
      addTearDown(container.dispose);
      container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
      container.listen(
        clusterPreviewSelectionProvider,
        (_, _) {},
        fireImmediately: true,
      );

      // A flat camera's own visible ground is much smaller than a tilted
      // one's far field reaches (that compression is exactly what pitch
      // buys) -- so unlike the high-tilt case above, this pile shares the
      // pose's own target instead of reusing [farPoint]. Below the spacing
      // tilt floor, position is beside the point anyway: nothing should be
      // rejected regardless of where the pile sits.
      fakeClusters.set([
        _cluster('p1', centroid: const (lat: 0, lng: 0)),
        _cluster('p2', centroid: const (lat: 0, lng: 0)),
      ]);

      final selection = container.read(clusterPreviewSelectionProvider);
      expect(selection.map((c) => c.leader.id), unorderedEquals(['p1', 'p2']));
    });
  });
}
