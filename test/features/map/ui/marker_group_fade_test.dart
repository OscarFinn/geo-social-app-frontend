import 'dart:ui' as ui;

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart' show EdgeInsets;
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/camera_projection.dart';
import 'package:geo_social/core/engines/map_render/fade_table.dart';
import 'package:geo_social/core/engines/map_render/frame_solver.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/priority_window.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_group.dart';
import 'package:geo_social/features/map/ui/marker/marker_style.dart';

import '../../../support/fake_maplibre_platform.dart';

/// A single-member cluster at [lat]/[lng], centred at [centroidLat]/
/// [centroidLng] — mirrors
/// `marker_group_geometry_characterisation_test.dart`'s own fixture builder.
MarkerCluster _cluster(
  String id, {
  required double lat,
  required double lng,
  required double centroidLat,
  required double centroidLng,
  required PostType postType,
}) => MarkerCluster(
  seed: NearPoint(
    id: id,
    lat: lat,
    lng: lng,
    score: 0,
    publishedAt: DateTime.utc(2026, 1, 1),
    visibility: Visibility.public,
    isFriend: false,
    isOwn: false,
    postType: postType,
  ),
  count: 1,
  radiusMetres: 100,
  spread: 0,
  memberIds: [id],
  hull: const [],
  centroid: (lat: centroidLat, lng: centroidLng),
);

const _targetLat = 51.5074;
const _targetLng = -0.1278;
const _viewportSize = ui.Size(390, 844);
const _pose = CameraPosition(
  target: LatLng(_targetLat, _targetLng),
  zoom: 15,
  bearing: 0,
  tilt: 0,
);

/// Sits squarely on the camera target — its card lands centred on screen,
/// comfortably inside any window that isn't pathologically narrow.
final _insideCluster = _cluster(
  'inside-a',
  lat: _targetLat,
  lng: _targetLng,
  centroidLat: _targetLat,
  centroidLng: _targetLng,
  postType: PostType.textOnly,
);

/// 0.05 degrees north of the target — at this zoom, hundreds of screen
/// pixels away from centre, comfortably outside any window with real
/// insets.
final _outsideCluster = _cluster(
  'outside-b',
  lat: _targetLat + 0.05,
  lng: _targetLng,
  centroidLat: _targetLat + 0.05,
  centroidLng: _targetLng,
  postType: PostType.textOnly,
);

/// The fade table `MarkerGroup.publish` should derive for [_pose]/
/// [_viewportSize] against [priorityWindow]/[falloffFraction]/[floorOpacity]
/// — built from the same pure engine functions the sink calls
/// (`solveFrameGeometry`, `PriorityWindow.classify`, `buildFadeTable`), so
/// this file's job is checking the sink threads their output through to the
/// right layer writes, not re-deriving the geometry by hand.
Map<String, double> _expectedFadeTable({
  required PriorityWindow priorityWindow,
  required double falloffFraction,
  required double floorOpacity,
}) {
  final projection = CameraProjection(
    targetLat: _pose.target.latitude,
    targetLng: _pose.target.longitude,
    zoom: _pose.zoom,
    bearingDegrees: _pose.bearing,
    tiltDegrees: _pose.tilt,
    viewportWidth: _viewportSize.width,
    viewportHeight: _viewportSize.height,
    insetTop: 0,
    insetBottom: 0,
    insetLeft: 0,
    insetRight: 0,
  );
  final classifications = <String, WindowClassification?>{};
  for (final cluster in [_insideCluster, _outsideCluster]) {
    final frame = solveFrameGeometry(
      projection: projection,
      centroidLat: cluster.centroid.lat,
      centroidLng: cluster.centroid.lng,
      frameSize: kMarkerStyle.textSize,
      cardFloatPx: kMarkerStyle.cardFloatPx,
    );
    classifications[cluster.seed.id] = frame == null
        ? null
        : priorityWindow.classify(frame.rect, _viewportSize);
  }
  return buildFadeTable(
    classifications,
    screenHeight: _viewportSize.height,
    falloffFraction: falloffFraction,
    floorOpacity: floorOpacity,
  );
}

/// Parses a `['match', input, id1, out1, id2, out2, ..., fallback]`
/// expression into a plain seed-id → opacity map, so an assertion can
/// compare it against a hand-built expected table irrespective of arm
/// order.
Map<String, double> _matchTable(Object? expression) {
  final list = expression! as List;
  final arms = list.sublist(2, list.length - 1);
  final table = <String, double>{};
  for (var i = 0; i < arms.length; i += 2) {
    table[arms[i] as String] = (arms[i + 1] as num).toDouble();
  }
  return table;
}

void main() {
  const priorityWindow = PriorityWindow(
    topInsetFraction: 0.35,
    bottomInsetFraction: 0.35,
  );
  const falloffFraction = 0.1;
  const floorOpacity = 0.4;

  final expectedFade = _expectedFadeTable(
    priorityWindow: priorityWindow,
    falloffFraction: falloffFraction,
    floorOpacity: floorOpacity,
  );

  test('sanity check: the fixture markers really do land on opposite sides of '
      'the window, which is what every assertion below depends on', () {
    expect(expectedFade['inside-a'], 1.0);
    expect(expectedFade['outside-b'], lessThan(1.0));
  });

  ({FakeMapLibrePlatform platform, MarkerGroup group}) buildGroup() {
    final platform = FakeMapLibrePlatform();
    final controller = MapLibreMapController(
      maplibrePlatform: platform,
      annotationOrder: const [],
      annotationConsumeTapEvents: const [],
    );
    final group = MarkerGroup(
      controller: () => controller,
      selectedClusters: () => [_insideCluster, _outsideCluster],
      contentInsets: () => EdgeInsets.zero,
      devicePixelRatio: () => 1.0,
      priorityWindow: priorityWindow,
      fadeFalloffFraction: falloffFraction,
      fadeFloorOpacity: floorOpacity,
    );
    return (platform: platform, group: group);
  }

  test('a publish writes the fade table into the card layer, restating its '
      'full property set', () {
    final (:platform, :group) = buildGroup();

    group.publish(_pose, _viewportSize);

    final writes = platform
        .callsFor('setLayerProperties')
        .where((c) => c.positionalArgs[0] == kCardLayer)
        .toList();
    expect(writes, hasLength(1));
    final props = writes.single.positionalArgs[1] as Map<String, dynamic>;

    expect(props['icon-image'], ['get', 'iconImage']);
    expect(props['icon-size'], 1);
    expect(props['icon-anchor'], 'bottom');
    expect(props['icon-translate'], [0, -kMarkerStyle.cardFloatPx]);
    expect(props['icon-translate-anchor'], 'viewport');
    expect(props['icon-rotation-alignment'], 'viewport');
    expect(props['icon-pitch-alignment'], 'viewport');
    expect(props['icon-allow-overlap'], true);
    expect(props['symbol-z-order'], 'viewport-y');
    expect(_matchTable(props['icon-opacity']), expectedFade);
  });

  test('a publish writes the fade table into the dot layer, restating its '
      'full property set', () {
    final (:platform, :group) = buildGroup();

    group.publish(_pose, _viewportSize);

    final writes = platform
        .callsFor('setLayerProperties')
        .where((c) => c.positionalArgs[0] == kMarkerDotLayer)
        .toList();
    expect(writes, hasLength(1));
    final props = writes.single.positionalArgs[1] as Map<String, dynamic>;

    expect(props['circle-pitch-alignment'], 'map');
    expect(props['circle-pitch-scale'], 'map');
    expect(props['circle-radius'], isNotNull);
    expect(props['circle-color'], isNotNull);
    expect(_matchTable(props['circle-opacity']), expectedFade);
  });

  test('a landed publish multiplies the reveal factor into the connector '
      "layers' fade, restating their full property set", () {
    fakeAsync((async) {
      final (:platform, :group) = buildGroup();

      group.publish(_pose, _viewportSize);
      async.flushMicrotasks();
      // Past the 800ms placement-flicker window the reveal timer waits
      // out before the connectors are shown at full reveal.
      async.elapse(const Duration(milliseconds: 900));

      for (final layer in [kConnectorLayer, kConnectorPointerLayer]) {
        final writes = platform
            .callsFor('setLayerProperties')
            .where((c) => c.positionalArgs[0] == layer)
            .toList();
        expect(writes, isNotEmpty, reason: '$layer got no property write');
        final props = writes.last.positionalArgs[1] as Map<String, dynamic>;

        expect(props['visibility'], 'visible');
        expect(props['icon-image'], ['get', 'iconImage']);
        expect(props['icon-anchor'], 'center');
        expect(props['icon-rotation-alignment'], 'viewport');
        expect(props['icon-pitch-alignment'], 'viewport');
        expect(props['icon-allow-overlap'], true);
        expect(props['icon-ignore-placement'], true);

        final opacityExpr = props['icon-opacity'] as List;
        expect(opacityExpr[0], '*');
        expect(opacityExpr[1], 1.0);
        expect(_matchTable(opacityExpr[2]), expectedFade);
      }
    });
  });
}
