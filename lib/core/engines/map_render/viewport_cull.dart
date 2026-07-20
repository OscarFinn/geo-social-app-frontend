import 'package:geo_social/core/engines/clustering/marker_cluster.dart';

/// A lat/lng bounding box in plain degrees — no maplibre types, so the cull
/// stays testable without native plugins (per architecture rules).
typedef ViewportBounds = ({
  double minLat,
  double maxLat,
  double minLng,
  double maxLng,
});

/// Expands [b] by [fraction] × span on each side, per axis, so the pad scales
/// with the current view rather than a fixed metre distance.
ViewportBounds padBounds(ViewportBounds b, double fraction) {
  final latPad = (b.maxLat - b.minLat) * fraction;
  final lngPad = (b.maxLng - b.minLng) * fraction;
  return (
    minLat: b.minLat - latPad,
    maxLat: b.maxLat + latPad,
    minLng: b.minLng - lngPad,
    maxLng: b.maxLng + lngPad,
  );
}

/// Keeps clusters whose centroid falls inside [b] (inclusive); order
/// preserved. The pad already absorbs cells straddling the edge, so a
/// centroid check is enough — no per-hull geometry needed.
List<MarkerCluster> cullClustersToBounds(
  List<MarkerCluster> clusters,
  ViewportBounds b,
) {
  return [
    for (final c in clusters)
      if (c.centroid.lat >= b.minLat &&
          c.centroid.lat <= b.maxLat &&
          c.centroid.lng >= b.minLng &&
          c.centroid.lng <= b.maxLng)
        c,
  ];
}
