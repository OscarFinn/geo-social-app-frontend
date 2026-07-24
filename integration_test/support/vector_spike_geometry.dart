/// Convex-polygon clipping for the vector patina spike: Sutherland–Hodgman
/// for closed rings, a parametric per-segment clip for open polylines.
/// `clipTileToQuad` (`lib/core/engines/map_render/view_quad.dart`) runs the
/// same edge-walk fixed to a 4-vertex tile square; these generalise it to
/// any convex clip polygon (a hex cell's 5/6 vertices, or a tile-bounds
/// rectangle) so one pair of functions serves both clip passes the spike
/// needs. Spike-local: the target implementation's own clip primitives are
/// a design-pass decision, not this rig's to make.
library;

import 'dart:typed_data';

import 'package:geo_social/core/engines/map_render/view_quad.dart';

/// [subject] (an implicitly-closed vertex ring, matching `FarCell.boundary`'s
/// own "no repeated first vertex" convention) clipped against convex [clip]
/// (same convention, either winding). Fewer than 3 returned vertices means
/// no overlap.
List<GroundPoint> clipRingToConvex(
  List<GroundPoint> subject,
  List<GroundPoint> clip,
) {
  if (subject.length < 3 || clip.length < 3) return const [];

  var area2 = 0.0;
  for (var i = 0; i < clip.length; i++) {
    final a = clip[i];
    final b = clip[(i + 1) % clip.length];
    area2 += a.mx * b.my - b.mx * a.my;
  }
  final sign = area2 >= 0 ? 1.0 : -1.0;

  var poly = subject;
  for (var i = 0; i < clip.length && poly.isNotEmpty; i++) {
    final a = clip[i];
    final b = clip[(i + 1) % clip.length];
    double side(GroundPoint p) =>
        sign * ((b.mx - a.mx) * (p.my - a.my) - (b.my - a.my) * (p.mx - a.mx));

    final input = poly;
    poly = <GroundPoint>[];
    for (var j = 0; j < input.length; j++) {
      final prev = input[(j + input.length - 1) % input.length];
      final cur = input[j];
      final dPrev = side(prev);
      final dCur = side(cur);
      GroundPoint cut() {
        final t = dPrev / (dPrev - dCur);
        return (
          mx: prev.mx + t * (cur.mx - prev.mx),
          my: prev.my + t * (cur.my - prev.my),
        );
      }

      if (dCur >= 0) {
        if (dPrev < 0) poly.add(cut());
        poly.add(cur);
      } else if (dPrev >= 0) {
        poly.add(cut());
      }
    }
  }
  final deduped = _dedupeCyclic(poly);
  return deduped.length < 3 ? const [] : deduped;
}

/// A vertex exactly on a clip edge (`d == 0`) makes `cut()` coincide with
/// the vertex itself, so the edge-walk above emits it twice in a row —
/// consecutive-duplicate rings are invalid GeoJSON polygons (MapLibre's
/// native parser rejects them outright rather than rendering a degenerate
/// shape). Collapses exact-or-near-exact consecutive duplicates, wrapping
/// around the last-to-first pair since the ring is implicitly closed.
const double _kDedupeEpsilon = 1e-9;

List<GroundPoint> _dedupeCyclic(List<GroundPoint> points) {
  if (points.length < 2) return points;
  final out = <GroundPoint>[];
  for (var i = 0; i < points.length; i++) {
    final p = points[i];
    if (out.isNotEmpty) {
      final last = out.last;
      if ((p.mx - last.mx).abs() < _kDedupeEpsilon &&
          (p.my - last.my).abs() < _kDedupeEpsilon) {
        continue;
      }
    }
    out.add(p);
  }
  while (out.length > 1 &&
      (out.first.mx - out.last.mx).abs() < _kDedupeEpsilon &&
      (out.first.my - out.last.my).abs() < _kDedupeEpsilon) {
    out.removeLast();
  }
  return out;
}

/// One segment's clip interval against convex [clip]: `t` in `[0, 1]` along
/// `p0 -> p1`, narrowed by every clip edge's half-plane (Cyrus–Beck). `null`
/// means the segment misses [clip] entirely.
({double tEnter, double tExit})? _clipSegmentInterval(
  GroundPoint p0,
  GroundPoint p1,
  List<GroundPoint> clip,
  double sign,
) {
  var tEnter = 0.0;
  var tExit = 1.0;
  for (var i = 0; i < clip.length; i++) {
    final a = clip[i];
    final b = clip[(i + 1) % clip.length];
    double side(GroundPoint p) =>
        sign * ((b.mx - a.mx) * (p.my - a.my) - (b.my - a.my) * (p.mx - a.mx));
    final d0 = side(p0);
    final d1 = side(p1);
    final delta = d1 - d0;
    if (delta == 0) {
      if (d0 < 0) return null; // parallel to this edge and outside it
      continue; // parallel and inside — doesn't narrow the interval
    }
    final t = d0 / (d0 - d1);
    if (delta > 0) {
      if (t > tEnter) tEnter = t;
    } else {
      if (t < tExit) tExit = t;
    }
    if (tEnter > tExit) return null;
  }
  return (tEnter: tEnter, tExit: tExit);
}

/// [line] (an open polyline) clipped against convex [clip], as however many
/// surviving sub-polylines the crossings produce — a line that exits and
/// re-enters [clip] comes back as separate entries. Consecutive segments
/// that clip to a shared, unclipped original vertex are stitched into one
/// polyline rather than emitted as touching singletons.
List<List<GroundPoint>> clipPolylineToConvex(
  List<GroundPoint> line,
  List<GroundPoint> clip,
) {
  if (line.length < 2 || clip.length < 3) return const [];

  var area2 = 0.0;
  for (var i = 0; i < clip.length; i++) {
    final a = clip[i];
    final b = clip[(i + 1) % clip.length];
    area2 += a.mx * b.my - b.mx * a.my;
  }
  final sign = area2 >= 0 ? 1.0 : -1.0;

  final results = <List<GroundPoint>>[];
  List<GroundPoint>? current;
  var prevTouchedEnd = false;

  for (var i = 0; i < line.length - 1; i++) {
    final p0 = line[i];
    final p1 = line[i + 1];
    final interval = _clipSegmentInterval(p0, p1, clip, sign);
    if (interval == null) {
      if (current != null) results.add(current);
      current = null;
      prevTouchedEnd = false;
      continue;
    }
    final start = (
      mx: p0.mx + interval.tEnter * (p1.mx - p0.mx),
      my: p0.my + interval.tEnter * (p1.my - p0.my),
    );
    final end = (
      mx: p0.mx + interval.tExit * (p1.mx - p0.mx),
      my: p0.my + interval.tExit * (p1.my - p0.my),
    );
    final continuous =
        current != null && prevTouchedEnd && interval.tEnter == 0.0;
    if (continuous) {
      current.add(end);
    } else {
      if (current != null) results.add(current);
      current = [start, end];
    }
    prevTouchedEnd = interval.tExit == 1.0;
  }
  if (current != null) results.add(current);
  return results;
}

/// The four corners of tile `(zoom, x, y)` in ground mercator fraction,
/// perimeter order — the tile-bounds clip polygon that kills MVT buffer
/// duplicates once every tile's own features are clipped to it before
/// merging.
List<GroundPoint> tileBoundsRing(int zoom, int x, int y) {
  final n = (1 << zoom).toDouble();
  return [
    (mx: x / n, my: y / n),
    (mx: (x + 1) / n, my: y / n),
    (mx: (x + 1) / n, my: (y + 1) / n),
    (mx: x / n, my: (y + 1) / n),
  ];
}

List<GroundPoint> flatToGroundPoints(Float64List flat) => [
  for (var i = 0; i < flat.length; i += 2) (mx: flat[i], my: flat[i + 1]),
];

Float64List groundPointsToFlat(List<GroundPoint> points) {
  final out = Float64List(points.length * 2);
  for (var i = 0; i < points.length; i++) {
    out[i * 2] = points[i].mx;
    out[i * 2 + 1] = points[i].my;
  }
  return out;
}

typedef SpikeBbox = ({double minX, double maxX, double minY, double maxY});

SpikeBbox bboxOfPoints(List<GroundPoint> points) {
  var minX = double.infinity, maxX = -double.infinity;
  var minY = double.infinity, maxY = -double.infinity;
  for (final p in points) {
    if (p.mx < minX) minX = p.mx;
    if (p.mx > maxX) maxX = p.mx;
    if (p.my < minY) minY = p.my;
    if (p.my > maxY) maxY = p.my;
  }
  return (minX: minX, maxX: maxX, minY: minY, maxY: maxY);
}

bool bboxesOverlap(SpikeBbox a, SpikeBbox b) =>
    a.minX <= b.maxX && a.maxX >= b.minX && a.minY <= b.maxY && a.maxY >= b.minY;
