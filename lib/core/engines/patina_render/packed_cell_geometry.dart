/// Flat-array packed geometry for the vector patina cell cache (see
/// `docs/patina-vector-plan.md`, "Cell cache" — a byte-accounted budget,
/// and "Flagged decisions" — cell-local Uint16 quantisation) — the only
/// internal geometry representation between clip and publish; GeoJSON
/// exists only transiently at publish time. Coordinates quantise onto a
/// cell-local `Uint16` grid, a quarter the size of the equivalent
/// `Float64List` buffer at the ~7mm resolution a res-9 cell needs; an
/// `originX`/`originY`/`scaleX`/`scaleY` header per container locates that
/// grid in mercator fraction, so a cell's cache footprint is real,
/// measurable bytes rather than object-graph overhead.
library;

import 'dart:typed_data';

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show GroundPoint;

/// A container's quantisation grid frame: the cell's own mercator-fraction
/// bounding box. [PackedPolygons.fromFeatures]/[PackedLines.fromLines]
/// derive their own `originX`/`originY`/`scaleX`/`scaleY` header from this
/// once, per call.
typedef CellBbox = ({double minX, double minY, double maxX, double maxY});

/// The largest `Uint16` grid index — `2^16 - 1` — so a container's own
/// `extent / _kMaxGridIndex` scale places grid index `0` at its bbox's own
/// min and grid index [_kMaxGridIndex] exactly at its bbox's own max.
const int _kMaxGridIndex = 65535;

/// Bytes for one container's quantisation header — `originX`/`originY`/
/// `scaleX`/`scaleY`, one `double` (8 bytes) each.
const int _kHeaderBytes = 4 * 8;

/// One quantisation axis derived from a [CellBbox] edge pair: [origin] is
/// the lower bound, [scale] is mercator fraction per grid step. A
/// zero-extent axis (`max == min`) stores [scale] `0` — every vertex on
/// that axis quantises to grid index `0` and decodes back to exactly
/// [origin], since there is no span to resolve.
({double origin, double scale}) _axis(double min, double max) {
  final extent = max - min;
  return (origin: min, scale: extent == 0 ? 0 : extent / _kMaxGridIndex);
}

int _quantize(double v, double origin, double scale) {
  if (scale == 0) return 0;
  return ((v - origin) / scale).round().clamp(0, _kMaxGridIndex).toInt();
}

({double x, double y}) _decodeVertex(
  Uint16List coords,
  int vertexIndex,
  double originX,
  double originY,
  double scaleX,
  double scaleY,
) => (
  x: originX + coords[vertexIndex * 2] * scaleX,
  y: originY + coords[vertexIndex * 2 + 1] * scaleY,
);

Float64List _decodeAll(
  Uint16List coords,
  double originX,
  double originY,
  double scaleX,
  double scaleY,
) {
  final out = Float64List(coords.length);
  for (var i = 0; i < coords.length; i += 2) {
    out[i] = originX + coords[i] * scaleX;
    out[i + 1] = originY + coords[i + 1] * scaleY;
  }
  return out;
}

/// One polygon feature's input to [PackedPolygons.fromFeatures]: its class
/// id plus its own rings, outer ring first and any holes after — the shape
/// `cell_clip.dart`'s `clipRingToConvex` output already comes in.
typedef PackedPolygonFeatureInput = ({
  int classId,
  List<List<GroundPoint>> rings,
});

/// Packed polygon features clipped to one cell, as flat arrays over one
/// cell-local quantised coordinate buffer:
///
/// - [coords] holds every ring's vertices back to back, as interleaved
///   `x, y` grid-index pairs (`Uint16`, `0` to `65535`) on the cell-local
///   grid [originX]/[originY]/[scaleX]/[scaleY] locate in mercator
///   fraction — [coordAt] decodes one vertex, [decodeCoords] the whole
///   buffer.
/// - [ringStarts] holds one entry per ring: the vertex index into [coords]
///   (see [coordAt]) where that ring begins. A ring's vertices run up to
///   the next ring's start, or to the end of [coords] for the last ring.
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
    required this.originX,
    required this.originY,
    required this.scaleX,
    required this.scaleY,
  });

  final Uint16List coords;
  final Int32List ringStarts;
  final Int32List featureRingStarts;
  final Int32List classIds;

  /// Grid origin (mercator fraction) [coords]' x/y grid indices are
  /// measured from — the quantisation bbox's own `minX`/`minY`.
  final double originX;
  final double originY;

  /// Mercator fraction per grid step for [coords]' x/y axes. `0` for a
  /// zero-extent axis, where every vertex quantises to grid index `0` and
  /// decodes back to [originX]/[originY].
  final double scaleX;
  final double scaleY;

  /// Sum of every underlying buffer's byte length plus the 32-byte
  /// quantisation header — the currency the cell cache's byte budget is
  /// measured in.
  int get byteSizeBytes =>
      coords.lengthInBytes +
      ringStarts.lengthInBytes +
      featureRingStarts.lengthInBytes +
      classIds.lengthInBytes +
      _kHeaderBytes;

  bool get isEmpty => classIds.isEmpty;

  /// Decodes the vertex at [vertexIndex] — a 0-based count of `x, y` pairs
  /// into [coords], the same unit [ringStarts] addresses — back to
  /// mercator fraction.
  ({double x, double y}) coordAt(int vertexIndex) =>
      _decodeVertex(coords, vertexIndex, originX, originY, scaleX, scaleY);

  /// Every vertex in [coords] decoded back to mercator fraction, as one
  /// interleaved `x, y` buffer — for a consumer that wants a straight
  /// buffer rather than per-vertex [coordAt] calls.
  Float64List decodeCoords() =>
      _decodeAll(coords, originX, originY, scaleX, scaleY);

  /// Assembles packed polygons from [features], quantised against [bbox].
  /// Allocates every flat array once at its final size — a first pass over
  /// [features] sizes the buffers, a second pass fills them — rather than
  /// growing per-append.
  factory PackedPolygons.fromFeatures(
    List<PackedPolygonFeatureInput> features, {
    required CellBbox bbox,
  }) {
    var ringCount = 0;
    var vertexCount = 0;
    for (final feature in features) {
      ringCount += feature.rings.length;
      for (final ring in feature.rings) {
        vertexCount += ring.length;
      }
    }

    final x = _axis(bbox.minX, bbox.maxX);
    final y = _axis(bbox.minY, bbox.maxY);

    final coords = Uint16List(vertexCount * 2);
    final ringStarts = Int32List(ringCount);
    final featureRingStarts = Int32List(features.length);
    final classIds = Int32List(features.length);

    var vertexIndex = 0;
    var ringIndex = 0;
    for (var f = 0; f < features.length; f++) {
      final feature = features[f];
      featureRingStarts[f] = ringIndex;
      classIds[f] = feature.classId;
      for (final ring in feature.rings) {
        ringStarts[ringIndex] = vertexIndex;
        ringIndex++;
        for (final point in ring) {
          coords[vertexIndex * 2] = _quantize(point.mx, x.origin, x.scale);
          coords[vertexIndex * 2 + 1] = _quantize(point.my, y.origin, y.scale);
          vertexIndex++;
        }
      }
    }

    return PackedPolygons(
      coords: coords,
      ringStarts: ringStarts,
      featureRingStarts: featureRingStarts,
      classIds: classIds,
      originX: x.origin,
      originY: y.origin,
      scaleX: x.scale,
      scaleY: y.scale,
    );
  }
}

/// One line's input to [PackedLines.fromLines]: its class id plus its own
/// vertices — the shape one `cell_clip.dart` `clipPolylineToConvex`
/// stitched run already comes in.
typedef PackedLineInput = ({int classId, List<GroundPoint> points});

/// Packed polylines clipped to one cell, as flat arrays over one
/// cell-local quantised coordinate buffer:
///
/// - [coords] holds every line's vertices back to back, as interleaved
///   `x, y` grid-index pairs (`Uint16`, `0` to `65535`) on the cell-local
///   grid [originX]/[originY]/[scaleX]/[scaleY] locate in mercator
///   fraction — [coordAt] decodes one vertex, [decodeCoords] the whole
///   buffer.
/// - [lineStarts] holds one entry per line: the vertex index into [coords]
///   (see [coordAt]) where that line begins. A line's vertices run up to
///   the next line's start, or to the end of [coords] for the last line.
/// - [classIds] holds one entry per line — unlike [PackedPolygons], a line
///   never groups several of these under one owning feature.
class PackedLines {
  const PackedLines({
    required this.coords,
    required this.lineStarts,
    required this.classIds,
    required this.originX,
    required this.originY,
    required this.scaleX,
    required this.scaleY,
  });

  final Uint16List coords;
  final Int32List lineStarts;
  final Int32List classIds;

  /// Grid origin (mercator fraction) [coords]' x/y grid indices are
  /// measured from — the quantisation bbox's own `minX`/`minY`.
  final double originX;
  final double originY;

  /// Mercator fraction per grid step for [coords]' x/y axes. `0` for a
  /// zero-extent axis, where every vertex quantises to grid index `0` and
  /// decodes back to [originX]/[originY].
  final double scaleX;
  final double scaleY;

  /// Sum of every underlying buffer's byte length plus the 32-byte
  /// quantisation header — the currency the cell cache's byte budget is
  /// measured in.
  int get byteSizeBytes =>
      coords.lengthInBytes +
      lineStarts.lengthInBytes +
      classIds.lengthInBytes +
      _kHeaderBytes;

  bool get isEmpty => classIds.isEmpty;

  /// Decodes the vertex at [vertexIndex] — a 0-based count of `x, y` pairs
  /// into [coords], the same unit [lineStarts] addresses — back to
  /// mercator fraction.
  ({double x, double y}) coordAt(int vertexIndex) =>
      _decodeVertex(coords, vertexIndex, originX, originY, scaleX, scaleY);

  /// Every vertex in [coords] decoded back to mercator fraction, as one
  /// interleaved `x, y` buffer — for a consumer that wants a straight
  /// buffer rather than per-vertex [coordAt] calls.
  Float64List decodeCoords() =>
      _decodeAll(coords, originX, originY, scaleX, scaleY);

  /// Assembles packed lines from [lines], quantised against [bbox].
  /// Allocates every flat array once at its final size — a first pass over
  /// [lines] sizes the buffers, a second pass fills them — rather than
  /// growing per-append.
  factory PackedLines.fromLines(
    List<PackedLineInput> lines, {
    required CellBbox bbox,
  }) {
    var vertexCount = 0;
    for (final line in lines) {
      vertexCount += line.points.length;
    }

    final x = _axis(bbox.minX, bbox.maxX);
    final y = _axis(bbox.minY, bbox.maxY);

    final coords = Uint16List(vertexCount * 2);
    final lineStarts = Int32List(lines.length);
    final classIds = Int32List(lines.length);

    var vertexIndex = 0;
    for (var l = 0; l < lines.length; l++) {
      final line = lines[l];
      lineStarts[l] = vertexIndex;
      classIds[l] = line.classId;
      for (final point in line.points) {
        coords[vertexIndex * 2] = _quantize(point.mx, x.origin, x.scale);
        coords[vertexIndex * 2 + 1] = _quantize(point.my, y.origin, y.scale);
        vertexIndex++;
      }
    }

    return PackedLines(
      coords: coords,
      lineStarts: lineStarts,
      classIds: classIds,
      originX: x.origin,
      originY: y.origin,
      scaleX: x.scale,
      scaleY: y.scale,
    );
  }
}
