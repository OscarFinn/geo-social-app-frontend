/// Convex-polygon clip primitives for the vector patina geometry pipeline
/// (see `docs/patina-vector-plan.md`, "Geometry pipeline"), all working in
/// the ground mercator-fraction space `mercator_grid.dart` establishes.
/// Two clip passes share this contract: a data tile's exact bounds
/// (dropping MVT buffer duplicates before tiles merge) via
/// [tileBoundsRing], and a res-9 cell's hex boundary. Every ring here
/// follows `FarCell.boundary`'s convention: implicitly closed, no repeated
/// first vertex.
library;

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show GroundPoint;

/// [subject] (a closed ring) clipped against convex [clip] (either
/// winding), by Sutherland–Hodgman. Fewer than 3 returned vertices means no
/// overlap. The result never contains consecutive duplicate vertices,
/// including the cyclic last-to-first pair: a [clip] edge that passes
/// exactly through a [subject] vertex would otherwise emit that vertex
/// twice in a row, and a ring with a repeated point is invalid GeoJSON that
/// MapLibre's native parser rejects outright.
List<GroundPoint> clipRingToConvex(
  List<GroundPoint> subject,
  List<GroundPoint> clip,
) {
  if (subject.length < 3 || clip.length < 3) return const [];

  final sign = _windingSign(clip);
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

/// [line] (an open polyline) clipped against convex [clip], as however many
/// surviving sub-polylines the crossings produce — a line that exits and
/// re-enters [clip] comes back as separate entries, each a straight
/// Cyrus–Beck clip of the segment(s) it survived on. Consecutive segments
/// that both keep their shared, unclipped original vertex are stitched into
/// one polyline rather than emitted as two runs that merely touch.
List<List<GroundPoint>> clipPolylineToConvex(
  List<GroundPoint> line,
  List<GroundPoint> clip,
) {
  if (line.length < 2 || clip.length < 3) return const [];

  final sign = _windingSign(clip);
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
/// perimeter order — the clip polygon [clipRingToConvex] and
/// [clipPolylineToConvex] use to cut a decoded tile's features down to that
/// tile's own bounds before tiles merge.
List<GroundPoint> tileBoundsRing(int zoom, int x, int y) {
  final n = (1 << zoom).toDouble();
  return [
    (mx: x / n, my: y / n),
    (mx: (x + 1) / n, my: y / n),
    (mx: (x + 1) / n, my: (y + 1) / n),
    (mx: x / n, my: (y + 1) / n),
  ];
}

/// Shoelace winding sign of [clip] — `+1` for counter-clockwise, `-1` for
/// clockwise in mercator-fraction axes — so the half-plane tests below work
/// whichever way round the caller's vertices run.
double _windingSign(List<GroundPoint> clip) {
  var area2 = 0.0;
  for (var i = 0; i < clip.length; i++) {
    final a = clip[i];
    final b = clip[(i + 1) % clip.length];
    area2 += a.mx * b.my - b.mx * a.my;
  }
  return area2 >= 0 ? 1.0 : -1.0;
}

/// One segment's surviving clip interval against convex [clip]: `t` in
/// `[0, 1]` along `p0 -> p1`, narrowed by every clip edge's half-plane in
/// turn (Cyrus–Beck). `null` means the segment misses [clip] entirely.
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

/// A subject vertex landing exactly on a clip edge (side distance `0`,
/// approached from outside) both keeps the original vertex and cuts a new
/// one at the same place, so the edge-walk in [clipRingToConvex] can emit a
/// point twice in a row. Collapses exact-or-near-exact consecutive
/// duplicates, wrapping around the last-to-first pair since the ring is
/// implicitly closed.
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
