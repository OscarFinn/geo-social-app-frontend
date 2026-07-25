import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/cell_scheduler.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/models/far_cell.dart';

/// A real pinhole camera over a flat ground plane, trimmed from
/// `view_quad_test.dart`'s own synthetic camera — the independent ground
/// truth the row/extent ordering tests check the scheduler against.
class _TestCamera {
  _TestCamera({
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

  ({double sx, double sy}) project(double u, double v) {
    final rel = (x: u - groundX, y: v - groundY, z: -height);
    final xCam = _dot(rel, _right);
    final yCam = _dot(rel, _imageDown);
    final zCam = _dot(rel, _view);
    return (
      sx: screenW / 2 + _focal * xCam / zCam,
      sy: screenH / 2 + _focal * yCam / zCam,
    );
  }

  ({double mx, double my}) unprojectScreen(double sx, double sy) {
    final a = (sx - screenW / 2) / _focal;
    final c = (sy - screenH / 2) / _focal;
    final dir = (
      x: _right.x * a + _imageDown.x * c + _view.x,
      y: _right.y * a + _imageDown.y * c + _view.y,
      z: _right.z * a + _imageDown.z * c + _view.z,
    );
    final t = height / -dir.z;
    return (mx: groundX + dir.x * t, my: groundY + dir.y * t);
  }

  /// The four screen corners unprojected to ground, in the production
  /// Z-order (TL, TR, BL, BR).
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

double _dot(
  ({double x, double y, double z}) a,
  ({double x, double y, double z}) b,
) => a.x * b.x + a.y * b.y + a.z * b.z;

({double x, double y, double z}) _cross(
  ({double x, double y, double z}) a,
  ({double x, double y, double z}) b,
) => (
  x: a.y * b.z - a.z * b.y,
  y: a.z * b.x - a.x * b.z,
  z: a.x * b.y - a.y * b.x,
);

/// Metres to degrees of latitude (exact, any latitude) — or of longitude
/// near the equator, where the `cos(lat)` correction is negligible. Every
/// non-camera fixture below places cells this way so the expected distance/
/// corridor outcome is a round number instead of an approximation.
double _degForMetres(double metres) => metres / (pi / 180 * kEarthRadiusMetres);

GroundPoint _ground(double lat, double lng) =>
    (mx: mercatorXFraction(lng), my: mercatorYFraction(lat));

/// A small square boundary straight in lat/lng, centred on ([lat], [lng]).
FarCell _latLngCell(
  String id, {
  required double lat,
  required double lng,
  double halfDeg = 0.00002,
  int patina = 100,
}) {
  final corners = [
    (lat - halfDeg, lng - halfDeg),
    (lat - halfDeg, lng + halfDeg),
    (lat + halfDeg, lng + halfDeg),
    (lat + halfDeg, lng - halfDeg),
  ];
  final flat = <double>[];
  for (final c in corners) {
    flat
      ..add(c.$1)
      ..add(c.$2);
  }
  return FarCell(
    cellId: id,
    pulse: 0,
    patina: patina,
    friendIds: const [],
    lat: lat,
    lng: lng,
    boundary: Float64List.fromList(flat),
  );
}

/// A square boundary in mercator-fraction ground space, for the camera-
/// driven row/extent tests — each corner inverse-converted back to lat/lng
/// so [cellBoundaryToMercator] round-trips it to exactly `(cx, cy) ± half`.
FarCell _mercatorCell(
  String id, {
  required double cx,
  required double cy,
  required double half,
  int patina = 100,
}) {
  final corners = [
    (cx - half, cy - half),
    (cx + half, cy - half),
    (cx + half, cy + half),
    (cx - half, cy + half),
  ];
  final flat = <double>[];
  for (final c in corners) {
    flat
      ..add(latDegFromMercatorYFraction(c.$2))
      ..add(c.$1 * 360 - 180);
  }
  return FarCell(
    cellId: id,
    pulse: 0,
    patina: patina,
    friendIds: const [],
    lat: latDegFromMercatorYFraction(cy),
    lng: cx * 360 - 180,
    boundary: Float64List.fromList(flat),
  );
}

/// A covering quad for a lat/lng box, always with identical screen corners:
/// [GroundToScreen.fromPairs] then reports a degenerate fit (zero screen
/// extent), which routes every visible cell through rule 2's
/// ascending-distance fallback instead of screen-row/extent — the ordering
/// most non-camera tests want to reason about directly.
List<CornerPair> _quadCovering({
  required double minLat,
  required double maxLat,
  required double minLng,
  required double maxLng,
}) {
  const screen = (sx: 200.0, sy: 400.0);
  return [
    (ground: _ground(maxLat, minLng), screen: screen),
    (ground: _ground(maxLat, maxLng), screen: screen),
    (ground: _ground(minLat, minLng), screen: screen),
    (ground: _ground(minLat, maxLng), screen: screen),
  ];
}

CellScheduler _scheduler({
  int shardSize = 4,
  double bandStepMetres = 500,
  double bandCapMetres = 2500,
  double lookAheadMetres = 1500,
  double corridorHalfWidthMetres = 500,
  double movementFloorMetres = 50,
}) => CellScheduler(
  shardSize: shardSize,
  bandStepMetres: bandStepMetres,
  bandCapMetres: bandCapMetres,
  lookAheadMetres: lookAheadMetres,
  corridorHalfWidthMetres: corridorHalfWidthMetres,
  movementFloorMetres: movementFloorMetres,
);

/// Drains and completes every pending build until the serial gate goes
/// idle, returning each built shard's id keyed by its single cell's id.
/// Only meaningful when shardSize is 1, which every caller below pins.
Map<String, int> _buildAllSolo(CellScheduler scheduler) {
  final shardIds = <String, int>{};
  var commands = scheduler.takeCommands();
  while (commands.isNotEmpty) {
    for (final command in commands) {
      final shard = command as BuildShard;
      shardIds[shard.cells.single.cellId] = shard.shardId;
      scheduler.onShardBuilt(shard.shardId);
    }
    commands = scheduler.takeCommands();
  }
  return shardIds;
}

void main() {
  group('visibility (rule 1)', () {
    test('splits crusted cells into visible, banded, and dropped', () {
      final scheduler = _scheduler(shardSize: 1, bandCapMetres: 2000);
      final inView = _latLngCell('inView', lat: 10.0005, lng: 10.0005);
      final banded = _latLngCell(
        'banded',
        lat: 10.0 + _degForMetres(1200),
        lng: 10.0,
      );
      final dropped = _latLngCell(
        'dropped',
        lat: 10.0 + _degForMetres(2500),
        lng: 10.0,
      );
      final quad = _quadCovering(
        minLat: 10.0,
        maxLat: 10.001,
        minLng: 10.0,
        maxLng: 10.001,
      );

      scheduler.onFarCellsChanged([inView, banded, dropped]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 10.0, lng: 10.0),
        cameraTarget: (lat: 10.0, lng: 10.0),
      );

      final builtIds = <String>{};
      var commands = scheduler.takeCommands();
      while (commands.isNotEmpty) {
        for (final command in commands) {
          final shard = command as BuildShard;
          builtIds.add(shard.cells.single.cellId);
          scheduler.onShardBuilt(shard.shardId);
        }
        commands = scheduler.takeCommands();
      }
      expect(builtIds, {'inView', 'banded'});
    });
  });

  group('visible ordering (rule 2)', () {
    final camera = _TestCamera(
      groundX: 0.5,
      groundY: 0.5,
      height: 0.02,
      pitchDeg: 50,
      bearingDeg: 0,
      fovDeg: 70,
      screenW: 400,
      screenH: 800,
    );
    final cornerPairs = camera.cornerPairs();

    test('orders bottom-of-screen-first by the clipped centroid row', () {
      final scheduler = _scheduler(shardSize: 2);
      final near = _mercatorCell('near', cx: 0.5, cy: 0.51, half: 0.002);
      final far = _mercatorCell('far', cx: 0.5, cy: 0.6, half: 0.002);

      // Independent ground truth: project each cell's own centre (the
      // clipped ring is unclipped here, so its centroid is the centre)
      // directly through the camera, not through the fitted mapping.
      final nearSy = camera.project(0.5, 0.51).sy;
      final farSy = camera.project(0.5, 0.6).sy;
      expect(nearSy, greaterThan(farSy));

      scheduler.onFarCellsChanged([far, near]);
      scheduler.onSettle(
        cornerPairs: cornerPairs,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );

      final built = scheduler.takeCommands().single as BuildShard;
      expect(built.cells.map((c) => c.cellId), ['near', 'far']);
    });

    test('ties on row break by descending screen extent', () {
      final scheduler = _scheduler(shardSize: 2);
      final big = _mercatorCell('big', cx: 0.495, cy: 0.55, half: 0.008);
      final small = _mercatorCell('small', cx: 0.507, cy: 0.55, half: 0.002);

      // Same row (sy independent of mx at bearing 0), different footprint.
      expect(camera.project(0.495, 0.55).sy, camera.project(0.507, 0.55).sy);

      scheduler.onFarCellsChanged([small, big]);
      scheduler.onSettle(
        cornerPairs: cornerPairs,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );

      final built = scheduler.takeCommands().single as BuildShard;
      expect(built.cells.map((c) => c.cellId), ['big', 'small']);
    });

    test('degenerate fit falls back to ascending distance-to-user', () {
      final scheduler = _scheduler(shardSize: 2);
      final quad = _quadCovering(
        minLat: 20.0,
        maxLat: 20.002,
        minLng: 20.0,
        maxLng: 20.002,
      );
      final near = _latLngCell('near', lat: 20.0005, lng: 20.0005);
      final far = _latLngCell('far', lat: 20.0015, lng: 20.0015);

      scheduler.onFarCellsChanged([far, near]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 20.0, lng: 20.0),
        cameraTarget: (lat: 20.0, lng: 20.0),
      );

      final built = scheduler.takeCommands().single as BuildShard;
      expect(built.cells.map((c) => c.cellId), ['near', 'far']);
    });
  });

  group('bands (rule 3)', () {
    test('orders by ascending distance up to the cap, drops beyond it', () {
      final scheduler = _scheduler(shardSize: 4, bandCapMetres: 3000);
      final near = _latLngCell('near', lat: _degForMetres(600), lng: 0.0);
      final mid = _latLngCell('mid', lat: _degForMetres(1700), lng: 0.0);
      final withinCap = _latLngCell(
        'withinCap',
        lat: _degForMetres(2800),
        lng: 0.0,
      );
      final beyondCap = _latLngCell(
        'beyondCap',
        lat: _degForMetres(3400),
        lng: 0.0,
      );
      final quad = _quadCovering(
        minLat: 45.0,
        maxLat: 45.1,
        minLng: 45.0,
        maxLng: 45.1,
      );

      scheduler.onFarCellsChanged([beyondCap, withinCap, mid, near]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );

      final built = scheduler.takeCommands().single as BuildShard;
      expect(built.cells.map((c) => c.cellId), ['near', 'mid', 'withinCap']);
    });
  });

  group('pan-lookahead corridor (rule 4)', () {
    final dummy = _latLngCell('dummy', lat: 45.001, lng: 45.001);
    final pinQuad = _quadCovering(
      minLat: 45.0,
      maxLat: 45.002,
      minLng: 45.0,
      maxLng: 45.002,
    );
    final awayQuad = _quadCovering(
      minLat: 45.0,
      maxLat: 45.1,
      minLng: 45.0,
      maxLng: 45.1,
    );
    final ahead = _latLngCell('ahead', lat: _degForMetres(890), lng: 0.0);
    final offAxis = _latLngCell('offAxis', lat: 0.0, lng: _degForMetres(334));

    test('a cell ahead of motion beats a nearer off-axis cell', () {
      final scheduler = _scheduler(
        shardSize: 2,
        bandCapMetres: 2000,
        lookAheadMetres: 1500,
        corridorHalfWidthMetres: 300,
        movementFloorMetres: 50,
      );

      scheduler.onFarCellsChanged([dummy, ahead, offAxis]);
      scheduler.onSettle(
        cornerPairs: pinQuad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final pin = scheduler.takeCommands().single as BuildShard;
      expect(pin.cells.single.cellId, 'dummy');

      // ~556m north of the first settle's target: past the movement floor.
      scheduler.onSettle(
        cornerPairs: awayQuad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: _degForMetres(556), lng: 0.0),
      );
      expect(scheduler.takeCommands(), isEmpty); // gate still held by the pin

      scheduler.onShardBuilt(pin.shardId);
      final released = scheduler.takeCommands().single as BuildShard;
      expect(released.cells.map((c) => c.cellId), ['ahead', 'offAxis']);
    });

    test('no bias when the movement is below the floor', () {
      final scheduler = _scheduler(
        shardSize: 2,
        bandCapMetres: 2000,
        lookAheadMetres: 1500,
        corridorHalfWidthMetres: 300,
        movementFloorMetres: 50,
      );

      scheduler.onFarCellsChanged([dummy, ahead, offAxis]);
      scheduler.onSettle(
        cornerPairs: pinQuad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final pin = scheduler.takeCommands().single as BuildShard;

      // ~20m: below the 50m floor, so no movement vector forms.
      scheduler.onSettle(
        cornerPairs: awayQuad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: _degForMetres(20), lng: 0.0),
      );
      scheduler.takeCommands();

      scheduler.onShardBuilt(pin.shardId);
      final released = scheduler.takeCommands().single as BuildShard;
      expect(released.cells.map((c) => c.cellId), ['offAxis', 'ahead']);
    });

    test('no bias on the first settle', () {
      final scheduler = _scheduler(
        shardSize: 4,
        bandCapMetres: 2000,
        lookAheadMetres: 1500,
        corridorHalfWidthMetres: 300,
        movementFloorMetres: 50,
      );

      scheduler.onFarCellsChanged([ahead, offAxis]);
      scheduler.onSettle(
        cornerPairs: awayQuad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: _degForMetres(556), lng: 0.0),
      );

      final built = scheduler.takeCommands().single as BuildShard;
      expect(built.cells.map((c) => c.cellId), ['offAxis', 'ahead']);
    });
  });

  group('shards & serial gating (rules 5-6)', () {
    test('groups the queue into shards with monotonic ids, one in flight', () {
      final scheduler = _scheduler(shardSize: 2, bandCapMetres: 5000);
      final a = _latLngCell('a', lat: _degForMetres(400), lng: 0.0);
      final b = _latLngCell('b', lat: _degForMetres(800), lng: 0.0);
      final c = _latLngCell('c', lat: _degForMetres(1200), lng: 0.0);
      final d = _latLngCell('d', lat: _degForMetres(1600), lng: 0.0);
      final quad = _quadCovering(minLat: -1, maxLat: 3, minLng: -1, maxLng: 3);

      scheduler.onFarCellsChanged([d, c, b, a]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );

      final firstCommands = scheduler.takeCommands();
      expect(firstCommands, hasLength(1));
      final shard0 = firstCommands.single as BuildShard;
      expect(shard0.shardId, 0);
      expect(shard0.cells.map((c) => c.cellId), ['a', 'b']);

      scheduler.onShardBuilt(0);
      final secondCommands = scheduler.takeCommands();
      expect(secondCommands, hasLength(1));
      final shard1 = secondCommands.single as BuildShard;
      expect(shard1.shardId, 1);
      expect(shard1.cells.map((c) => c.cellId), ['c', 'd']);
    });

    test('visible-sourced shards always queue ahead of band-sourced ones', () {
      final scheduler = _scheduler(shardSize: 5, bandCapMetres: 2000);
      final visibleCell = _latLngCell('visible', lat: 50.0005, lng: 50.0005);
      final bandCell = _latLngCell('band', lat: _degForMetres(600), lng: 0.0);
      final quad = _quadCovering(
        minLat: 50.0,
        maxLat: 50.001,
        minLng: 50.0,
        maxLng: 50.001,
      );

      scheduler.onFarCellsChanged([bandCell, visibleCell]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );

      final first = scheduler.takeCommands().single as BuildShard;
      expect(first.cells.single.cellId, 'visible');
      expect(scheduler.takeCommands(), isEmpty);

      scheduler.onShardBuilt(first.shardId);
      final second = scheduler.takeCommands().single as BuildShard;
      expect(second.cells.single.cellId, 'band');
    });

    test('a cell already building or published is never re-enqueued', () {
      final scheduler = _scheduler(shardSize: 5);
      final cell = _latLngCell('solo', lat: 10.0005, lng: 10.0005);
      final quad = _quadCovering(
        minLat: 10.0,
        maxLat: 10.001,
        minLng: 10.0,
        maxLng: 10.001,
      );

      scheduler.onFarCellsChanged([cell]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final built = scheduler.takeCommands().single as BuildShard;

      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      expect(scheduler.takeCommands(), isEmpty); // still building

      scheduler.onShardBuilt(built.shardId);
      scheduler.takeCommands();

      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      expect(scheduler.takeCommands(), isEmpty); // now published
    });

    test('a failed shard is not retried until a later settle or diff', () {
      final scheduler = _scheduler(shardSize: 5);
      final cell = _latLngCell('solo', lat: 10.0005, lng: 10.0005);
      final quad = _quadCovering(
        minLat: 10.0,
        maxLat: 10.001,
        minLng: 10.0,
        maxLng: 10.001,
      );

      scheduler.onFarCellsChanged([cell]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final built = scheduler.takeCommands().single as BuildShard;
      expect(built.shardId, 0);

      scheduler.onShardBuildFailed(built.shardId);
      expect(scheduler.takeCommands(), isEmpty);

      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final retried = scheduler.takeCommands().single as BuildShard;
      expect(retried.shardId, 1);
      expect(retried.cells.single.cellId, 'solo');
    });
  });

  group('budget governor (rule 7)', () {
    test('halts band-sourced shards but never visible-sourced ones', () {
      final scheduler = _scheduler(shardSize: 5, bandCapMetres: 2000);
      final visibleCell = _latLngCell('visible', lat: 50.0005, lng: 50.0005);
      final bandCell = _latLngCell('band', lat: _degForMetres(600), lng: 0.0);
      final quad = _quadCovering(
        minLat: 50.0,
        maxLat: 50.001,
        minLng: 50.0,
        maxLng: 50.001,
      );

      scheduler.onBudgetPressure(true);
      scheduler.onFarCellsChanged([bandCell, visibleCell]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );

      final visibleShard = scheduler.takeCommands().single as BuildShard;
      expect(visibleShard.cells.single.cellId, 'visible');

      scheduler.onShardBuilt(visibleShard.shardId);
      expect(scheduler.takeCommands(), isEmpty);

      scheduler.onBudgetPressure(false);
      final bandShard = scheduler.takeCommands().single as BuildShard;
      expect(bandShard.cells.single.cellId, 'band');
    });
  });

  group('far-cell diffs (rule 8)', () {
    test('a change before any settle is held, not dropped', () {
      final scheduler = _scheduler(shardSize: 5);
      final cell = _latLngCell('solo', lat: 10.0005, lng: 10.0005);

      scheduler.onFarCellsChanged([cell]);
      expect(scheduler.takeCommands(), isEmpty);

      final quad = _quadCovering(
        minLat: 10.0,
        maxLat: 10.001,
        minLng: 10.0,
        maxLng: 10.001,
      );
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final built = scheduler.takeCommands().single as BuildShard;
      expect(built.cells.single.cellId, 'solo');
    });

    test('a strength change and a drop combine into one RecolourShards', () {
      final scheduler = _scheduler(shardSize: 1);
      final a = _latLngCell('a', lat: 10.0001, lng: 10.0001);
      final b = _latLngCell('b', lat: 10.0003, lng: 10.0001);
      final c = _latLngCell('c', lat: 10.0005, lng: 10.0001);
      final quad = _quadCovering(
        minLat: 10.0,
        maxLat: 10.001,
        minLng: 10.0,
        maxLng: 10.001,
      );

      scheduler.onFarCellsChanged([a, b, c]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final shardIds = _buildAllSolo(scheduler);
      expect(shardIds.keys.toSet(), {'a', 'b', 'c'});

      final aChanged = _latLngCell(
        'a',
        lat: a.lat,
        lng: a.lng,
        patina: a.patina + 50,
      );
      scheduler.onFarCellsChanged([aChanged, b]); // b unchanged, c dropped

      final commands = scheduler.takeCommands();
      expect(commands, hasLength(1));
      final recolour = commands.single as RecolourShards;
      expect(recolour.shardIds, {shardIds['a'], shardIds['c']});
    });

    test('a queued but unbuilt cell dropped from an update never builds', () {
      final scheduler = _scheduler(shardSize: 1);
      final a = _latLngCell('a', lat: 10.0005, lng: 10.0005);
      final b = _latLngCell('b', lat: 10.0006, lng: 10.0005);
      final quad = _quadCovering(
        minLat: 10.0,
        maxLat: 10.001,
        minLng: 10.0,
        maxLng: 10.001,
      );

      scheduler.onFarCellsChanged([a, b]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final builtFirst = scheduler.takeCommands().single as BuildShard;
      final keptCell = builtFirst.cells.single.cellId == 'a' ? a : b;

      scheduler.onFarCellsChanged([keptCell]); // the other cell drops out

      scheduler.onShardBuilt(builtFirst.shardId);
      expect(scheduler.takeCommands(), isEmpty);
    });
  });

  group('eviction (rule 10)', () {
    test('keeps an in-view-but-far shard, keeps within hysteresis, '
        'removes only out-of-view-and-far', () {
      final scheduler = _scheduler(
        shardSize: 1,
        bandCapMetres: 1000,
        bandStepMetres: 200,
      );
      final keptVisible = _latLngCell('keptVisible', lat: 5.0005, lng: 5.0005);
      final keptHysteresis = _latLngCell(
        'keptHysteresis',
        lat: _degForMetres(1100),
        lng: 0.0,
      );
      final removed = _latLngCell(
        'removed',
        lat: _degForMetres(1300),
        lng: 0.0,
      );
      final buildQuad = _quadCovering(
        minLat: -1,
        maxLat: 6,
        minLng: -1,
        maxLng: 6,
      );

      scheduler.onFarCellsChanged([keptVisible, keptHysteresis, removed]);
      scheduler.onSettle(
        cornerPairs: buildQuad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final shardIds = _buildAllSolo(scheduler);
      expect(shardIds.keys.toSet(), {
        'keptVisible',
        'keptHysteresis',
        'removed',
      });

      final evictionQuad = _quadCovering(
        minLat: 5.0,
        maxLat: 5.001,
        minLng: 5.0,
        maxLng: 5.001,
      );
      scheduler.onSettle(
        cornerPairs: evictionQuad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );

      final evictionCommands = scheduler.takeCommands();
      expect(evictionCommands, hasLength(1));
      final removeCommand = evictionCommands.single as RemoveShard;
      expect(removeCommand.shardId, shardIds['removed']);
    });
  });

  group('takeCommands', () {
    test('drains pending commands exactly once', () {
      final scheduler = _scheduler(shardSize: 5);
      final cell = _latLngCell('solo', lat: 10.0005, lng: 10.0005);
      final quad = _quadCovering(
        minLat: 10.0,
        maxLat: 10.001,
        minLng: 10.0,
        maxLng: 10.001,
      );

      scheduler.onFarCellsChanged([cell]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );

      expect(scheduler.takeCommands(), hasLength(1));
      expect(scheduler.takeCommands(), isEmpty);
    });
  });

  group('isShardBuilding', () {
    test('true for a freshly emitted shard, false once published', () {
      final scheduler = _scheduler(shardSize: 5);
      final cell = _latLngCell('solo', lat: 10.0005, lng: 10.0005);
      final quad = _quadCovering(
        minLat: 10.0,
        maxLat: 10.001,
        minLng: 10.0,
        maxLng: 10.001,
      );

      scheduler.onFarCellsChanged([cell]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final built = scheduler.takeCommands().single as BuildShard;
      expect(scheduler.isShardBuilding(built.shardId), isTrue);

      scheduler.onShardBuilt(built.shardId);
      expect(scheduler.isShardBuilding(built.shardId), isFalse);
    });

    test('false once a failed build clears the registry entry', () {
      final scheduler = _scheduler(shardSize: 5);
      final cell = _latLngCell('solo', lat: 10.0005, lng: 10.0005);
      final quad = _quadCovering(
        minLat: 10.0,
        maxLat: 10.001,
        minLng: 10.0,
        maxLng: 10.001,
      );

      scheduler.onFarCellsChanged([cell]);
      scheduler.onSettle(
        cornerPairs: quad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final built = scheduler.takeCommands().single as BuildShard;

      scheduler.onShardBuildFailed(built.shardId);
      expect(scheduler.isShardBuilding(built.shardId), isFalse);
    });

    test('false once an in-flight shard is evicted before it publishes', () {
      final scheduler = _scheduler(
        shardSize: 1,
        bandCapMetres: 1000,
        bandStepMetres: 0,
      );
      final cell = _latLngCell('solo', lat: 5.0005, lng: 5.0005);
      final buildQuad = _quadCovering(
        minLat: -1,
        maxLat: 6,
        minLng: -1,
        maxLng: 6,
      );

      scheduler.onFarCellsChanged([cell]);
      scheduler.onSettle(
        cornerPairs: buildQuad,
        userLocation: (lat: 0.0, lng: 0.0),
        cameraTarget: (lat: 0.0, lng: 0.0),
      );
      final built = scheduler.takeCommands().single as BuildShard;
      expect(scheduler.isShardBuilding(built.shardId), isTrue);

      // A settle whose view and band both miss the cell entirely evicts the
      // still-building shard — the notifier's own publish gate depends on
      // this being visible mid-build, not only after onShardBuilt.
      final evictionQuad = _quadCovering(
        minLat: 50.0,
        maxLat: 50.001,
        minLng: 50.0,
        maxLng: 50.001,
      );
      scheduler.onSettle(
        cornerPairs: evictionQuad,
        userLocation: (lat: 50.0005, lng: 50.0005),
        cameraTarget: (lat: 50.0005, lng: 50.0005),
      );
      expect(scheduler.takeCommands().whereType<RemoveShard>(), isNotEmpty);
      expect(scheduler.isShardBuilding(built.shardId), isFalse);
    });

    test('false for an id the scheduler has never assigned', () {
      final scheduler = _scheduler();
      expect(scheduler.isShardBuilding(999), isFalse);
    });
  });
}
