/// Fixed record of the on-device "translate" connector probe
/// (`integration_test/connector_probe_test.dart`, `docs/connector-probe-spec.md`),
/// captured 2026-07-26 on the iOS simulator and a Pixel 3 at pitch 55,
/// preserved here from the run logs (`/tmp/probe_sim_translate.log`,
/// `/tmp/probe_android_translate.log`) before they were lost to the next run.
///
/// Each anchor is a ground point; `sx`/`sy` is its own projected ("magenta")
/// screen position and `scale` is `CameraProjection.symbolPerspectiveScale`
/// there, exactly as the probe printed them. The ratio/displacement tables are
/// the probe's separately-measured result (`tool/connector_probe_analysis.py`
/// scanning the screenshot for the paired "cyan" square, translated by 120
/// commanded px) for the grid's four rows — a real-foot model is judged
/// against these, not against the anchors themselves.
library;

/// One ground anchor from a probe run's `PROBE_DATA` lines.
class ConnectorProbeAnchor {
  const ConnectorProbeAnchor({
    required this.index,
    required this.row,
    required this.col,
    required this.lat,
    required this.lng,
    required this.sx,
    required this.sy,
    required this.scale,
  });

  final int index;
  final int row;
  final int col;
  final double lat;
  final double lng;
  final double sx;
  final double sy;
  final double scale;
}

/// The probe run's camera pose and viewport, from its `PROBE_DATA` header
/// line.
class ConnectorProbePose {
  const ConnectorProbePose({
    required this.targetLat,
    required this.targetLng,
    required this.zoom,
    required this.tiltDegrees,
    required this.bearingDegrees,
    required this.viewportWidth,
    required this.viewportHeight,
    required this.devicePixelRatio,
  });

  final double targetLat;
  final double targetLng;
  final double zoom;
  final double tiltDegrees;
  final double bearingDegrees;
  final double viewportWidth;
  final double viewportHeight;
  final double devicePixelRatio;
}

/// One platform's whole probe run: the pose, the anchor grid, and the
/// measured cyan-square displacement at each grid row.
class ConnectorProbeFixture {
  const ConnectorProbeFixture({
    required this.pose,
    required this.anchors,
    required this.verticalRatioByRow,
    required this.horizontalDisplacementByRow,
  });

  final ConnectorProbePose pose;
  final List<ConnectorProbeAnchor> anchors;

  /// Ratio of the cyan square's measured vertical separation from its magenta
  /// pair to the commanded 120px translate, one entry per grid row (rows run
  /// top to bottom, so the ratio grows toward 1 as tilt's foreshortening
  /// eases further down the screen).
  final List<double> verticalRatioByRow;

  /// Measured horizontal displacement magnitude at the grid's off-centre
  /// columns (0.2/0.8), one entry per grid row. The centre column measures
  /// zero; column 0 (left) displaces positive, column 2 (right) negative —
  /// both converging toward the on-axis vanishing point, since bearing is ~0
  /// at this pose.
  final List<double> horizontalDisplacementByRow;
}

const kIosTranslateProbe = ConnectorProbeFixture(
  pose: ConnectorProbePose(
    targetLat: 51.50740000000003,
    targetLng: -0.12780000000000769,
    zoom: 17.0,
    tiltDegrees: 55.0,
    bearingDegrees: -0.0,
    viewportWidth: 440.0,
    viewportHeight: 956.0,
    devicePixelRatio: 3.0,
  ),
  anchors: [
    ConnectorProbeAnchor(
      index: 0,
      row: 0,
      col: 0,
      lat: 51.50922582286269,
      lng: -0.12872929934866306,
      sx: 88.0,
      sy: 239.0,
      scale: 0.8809876661048237,
    ),
    ConnectorProbeAnchor(
      index: 1,
      row: 0,
      col: 1,
      lat: 51.50922582286269,
      lng: -0.12780000000000769,
      sx: 220.0,
      sy: 239.0,
      scale: 0.8809876661048237,
    ),
    ConnectorProbeAnchor(
      index: 2,
      row: 0,
      col: 2,
      lat: 51.50922582286269,
      lng: -0.1268707006513239,
      sx: 352.0,
      sy: 239.0,
      scale: 0.8809876661048237,
    ),
    ConnectorProbeAnchor(
      index: 3,
      row: 1,
      col: 0,
      lat: 51.50769215930384,
      lng: -0.12854349732046444,
      sx: 88.0,
      sy: 430.2,
      scale: 0.9761975332209647,
    ),
    ConnectorProbeAnchor(
      index: 4,
      row: 1,
      col: 1,
      lat: 51.50769215930384,
      lng: -0.12780000000000769,
      sx: 220.0,
      sy: 430.2,
      scale: 0.9761975332209647,
    ),
    ConnectorProbeAnchor(
      index: 5,
      row: 1,
      col: 2,
      lat: 51.50769215930384,
      lng: -0.1270565026795225,
      sx: 352.0,
      sy: 430.2,
      scale: 0.9761975332209647,
    ),
    ConnectorProbeAnchor(
      index: 6,
      row: 2,
      col: 0,
      lat: 51.50666955565708,
      lng: -0.12841961323874784,
      sx: 88.0,
      sy: 621.4,
      scale: 1.071407400337106,
    ),
    ConnectorProbeAnchor(
      index: 7,
      row: 2,
      col: 1,
      lat: 51.50666955565708,
      lng: -0.12780000000000769,
      sx: 220.0,
      sy: 621.4,
      scale: 1.071407400337106,
    ),
    ConnectorProbeAnchor(
      index: 8,
      row: 2,
      col: 2,
      lat: 51.50666955565708,
      lng: -0.12718038676126753,
      sx: 352.0,
      sy: 621.4,
      scale: 1.071407400337106,
    ),
    ConnectorProbeAnchor(
      index: 9,
      row: 3,
      col: 0,
      lat: 51.50593904547377,
      lng: -0.12833111674007114,
      sx: 88.0,
      sy: 812.6,
      scale: 1.1666172674532467,
    ),
    ConnectorProbeAnchor(
      index: 10,
      row: 3,
      col: 1,
      lat: 51.50593904547377,
      lng: -0.12780000000000769,
      sx: 220.0,
      sy: 812.6,
      scale: 1.1666172674532467,
    ),
    ConnectorProbeAnchor(
      index: 11,
      row: 3,
      col: 2,
      lat: 51.50593904547377,
      lng: -0.12726888325994423,
      sx: 352.0,
      sy: 812.6,
      scale: 1.1666172674532467,
    ),
  ],
  verticalRatioByRow: [0.3153, 0.4875, 0.6931, 0.9333],
  horizontalDisplacementByRow: [6.5, 8.0, 9.5, 11.0],
);

const kAndroidTranslateProbe = ConnectorProbeFixture(
  pose: ConnectorProbePose(
    targetLat: 51.50740000000003,
    targetLng: -0.12780000000000769,
    zoom: 17.0,
    tiltDegrees: 55.0,
    bearingDegrees: -0.0,
    viewportWidth: 392.72727272727275,
    viewportHeight: 737.4545454545455,
    devicePixelRatio: 2.75,
  ),
  anchors: [
    ConnectorProbeAnchor(
      index: 0,
      row: 0,
      col: 0,
      lat: 51.50880843884602,
      lng: -0.12862945726988073,
      sx: 78.54545454545456,
      sy: 184.36363636363637,
      scale: 0.8809876661048238,
    ),
    ConnectorProbeAnchor(
      index: 1,
      row: 0,
      col: 1,
      lat: 51.50880843884602,
      lng: -0.12780000000000769,
      sx: 196.36363636363637,
      sy: 184.36363636363637,
      scale: 0.8809876661048238,
    ),
    ConnectorProbeAnchor(
      index: 2,
      row: 0,
      col: 2,
      lat: 51.50880843884602,
      lng: -0.12697054273010622,
      sx: 314.18181818181824,
      sy: 184.36363636363637,
      scale: 0.8809876661048238,
    ),
    ConnectorProbeAnchor(
      index: 3,
      row: 1,
      col: 0,
      lat: 51.507625370674205,
      lng: -0.12846361744306023,
      sx: 78.54545454545456,
      sy: 331.8545454545455,
      scale: 0.9761975332209647,
    ),
    ConnectorProbeAnchor(
      index: 4,
      row: 1,
      col: 1,
      lat: 51.507625370674205,
      lng: -0.12780000000000769,
      sx: 196.36363636363637,
      sy: 331.8545454545455,
      scale: 0.9761975332209647,
    ),
    ConnectorProbeAnchor(
      index: 5,
      row: 1,
      col: 2,
      lat: 51.507625370674205,
      lng: -0.12713638255692672,
      sx: 314.18181818181824,
      sy: 331.8545454545455,
      scale: 0.9761975332209647,
    ),
    ConnectorProbeAnchor(
      index: 6,
      row: 2,
      col: 0,
      lat: 51.506836539211484,
      lng: -0.12835304322135244,
      sx: 78.54545454545456,
      sy: 479.3454545454546,
      scale: 1.0714074003371057,
    ),
    ConnectorProbeAnchor(
      index: 7,
      row: 2,
      col: 1,
      lat: 51.506836539211484,
      lng: -0.12780000000000769,
      sx: 196.36363636363637,
      sy: 479.3454545454546,
      scale: 1.0714074003371057,
    ),
    ConnectorProbeAnchor(
      index: 8,
      row: 2,
      col: 2,
      lat: 51.506836539211484,
      lng: -0.1272469567786345,
      sx: 314.18181818181824,
      sy: 479.3454545454546,
      scale: 1.0714074003371057,
    ),
    ConnectorProbeAnchor(
      index: 9,
      row: 3,
      col: 0,
      lat: 51.50627302969923,
      lng: -0.1282740546109551,
      sx: 78.54545454545456,
      sy: 626.8363636363637,
      scale: 1.1666172674532467,
    ),
    ConnectorProbeAnchor(
      index: 10,
      row: 3,
      col: 1,
      lat: 51.50627302969923,
      lng: -0.12780000000000769,
      sx: 196.36363636363637,
      sy: 626.8363636363637,
      scale: 1.1666172674532467,
    ),
    ConnectorProbeAnchor(
      index: 11,
      row: 3,
      col: 2,
      lat: 51.50627302969923,
      lng: -0.12732594538903186,
      sx: 314.18181818181824,
      sy: 626.8363636363637,
      scale: 1.1666172674532467,
    ),
  ],
  verticalRatioByRow: [0.3106, 0.4788, 0.6818, 0.9091],
  horizontalDisplacementByRow: [7.6, 9.1, 10.9, 12.4],
);
