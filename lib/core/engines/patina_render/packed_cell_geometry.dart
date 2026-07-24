/// Flat-array packed geometry for the vector patina cell cache (see
/// `docs/patina-vector-plan.md`, "Cell cache" — a byte-accounted budget)
/// — the only internal geometry representation between clip and publish;
/// GeoJSON exists only transiently at publish time. One coordinate buffer
/// plus integer offset tables replace nested Dart lists, so a cell's cache
/// footprint is real, measurable bytes rather than object-graph overhead.
library;

import 'dart:typed_data';

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show GroundPoint;

/// One polygon feature's input to [PackedPolygons.fromFeatures]: its class
/// id plus its own rings, outer ring first and any holes after — the shape
/// `cell_clip.dart`'s `clipRingToConvex` output already comes in.
typedef PackedPolygonFeatureInput = ({
  int classId,
  List<List<GroundPoint>> rings,
});

/// Packed polygon features clipped to one cell, as flat arrays over one
/// coordinate buffer:
///
/// - [coords] holds every ring's vertices back to back, interleaved `x, y`
///   pairs in ground mercator fraction.
/// - [ringStarts] holds one entry per ring: the index into [coords] (a
///   multiple of 2, the ring's first vertex's `x`) where that ring begins.
///   A ring's vertices run up to the next ring's start, or to the end of
///   [coords] for the last ring.
/// - [featureRingStarts] holds one entry per feature: the index into
///   [ringStarts] where that feature's own rings begin. A feature owns one
///   or more rings — an outer ring plus any holes — running up to the next
///   feature's start, or to the end of [ringStarts] for the last feature.
/// - [classIds] holds one entry per feature.
class PackedPolygons {
  const PackedPolygons({
    required this.coords,
    required this.ringStarts,
    required this.featureRingStarts,
    required this.classIds,
  });

  final Float64List coords;
  final Int32List ringStarts;
  final Int32List featureRingStarts;
  final Int32List classIds;

  /// Sum of every underlying buffer's byte length — the currency the cell
  /// cache's byte budget is measured in.
  int get byteSizeBytes =>
      coords.lengthInBytes +
      ringStarts.lengthInBytes +
      featureRingStarts.lengthInBytes +
      classIds.lengthInBytes;

  bool get isEmpty => classIds.isEmpty;

  /// Assembles packed polygons from [features]. Allocates every flat array
  /// once at its final size — a first pass over [features] sizes the
  /// buffers, a second pass fills them — rather than growing per-append.
  factory PackedPolygons.fromFeatures(
    List<PackedPolygonFeatureInput> features,
  ) {
    var ringCount = 0;
    var coordCount = 0;
    for (final feature in features) {
      ringCount += feature.rings.length;
      for (final ring in feature.rings) {
        coordCount += ring.length * 2;
      }
    }

    final coords = Float64List(coordCount);
    final ringStarts = Int32List(ringCount);
    final featureRingStarts = Int32List(features.length);
    final classIds = Int32List(features.length);

    var coordIndex = 0;
    var ringIndex = 0;
    for (var f = 0; f < features.length; f++) {
      final feature = features[f];
      featureRingStarts[f] = ringIndex;
      classIds[f] = feature.classId;
      for (final ring in feature.rings) {
        ringStarts[ringIndex] = coordIndex;
        ringIndex++;
        for (final point in ring) {
          coords[coordIndex++] = point.mx;
          coords[coordIndex++] = point.my;
        }
      }
    }

    return PackedPolygons(
      coords: coords,
      ringStarts: ringStarts,
      featureRingStarts: featureRingStarts,
      classIds: classIds,
    );
  }
}

/// One line's input to [PackedLines.fromLines]: its class id plus its own
/// vertices — the shape one `cell_clip.dart` `clipPolylineToConvex`
/// stitched run already comes in.
typedef PackedLineInput = ({int classId, List<GroundPoint> points});

/// Packed polylines clipped to one cell, as flat arrays over one
/// coordinate buffer:
///
/// - [coords] holds every line's vertices back to back, interleaved `x, y`
///   pairs in ground mercator fraction.
/// - [lineStarts] holds one entry per line: the index into [coords] (a
///   multiple of 2, the line's first vertex's `x`) where that line begins.
///   A line's vertices run up to the next line's start, or to the end of
///   [coords] for the last line.
/// - [classIds] holds one entry per line — unlike [PackedPolygons], a line
///   never groups several of these under one owning feature.
class PackedLines {
  const PackedLines({
    required this.coords,
    required this.lineStarts,
    required this.classIds,
  });

  final Float64List coords;
  final Int32List lineStarts;
  final Int32List classIds;

  /// Sum of every underlying buffer's byte length — the currency the cell
  /// cache's byte budget is measured in.
  int get byteSizeBytes =>
      coords.lengthInBytes + lineStarts.lengthInBytes + classIds.lengthInBytes;

  bool get isEmpty => classIds.isEmpty;

  /// Assembles packed lines from [lines]. Allocates every flat array once
  /// at its final size — a first pass over [lines] sizes the buffers, a
  /// second pass fills them — rather than growing per-append.
  factory PackedLines.fromLines(List<PackedLineInput> lines) {
    var coordCount = 0;
    for (final line in lines) {
      coordCount += line.points.length * 2;
    }

    final coords = Float64List(coordCount);
    final lineStarts = Int32List(lines.length);
    final classIds = Int32List(lines.length);

    var coordIndex = 0;
    for (var l = 0; l < lines.length; l++) {
      final line = lines[l];
      lineStarts[l] = coordIndex;
      classIds[l] = line.classId;
      for (final point in line.points) {
        coords[coordIndex++] = point.mx;
        coords[coordIndex++] = point.my;
      }
    }

    return PackedLines(
      coords: coords,
      lineStarts: lineStarts,
      classIds: classIds,
    );
  }
}
