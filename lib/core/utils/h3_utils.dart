import 'dart:typed_data';

import 'package:h3_flutter/h3_flutter.dart';

final _h3 = H3Factory().load();

int resolutionForZoom(double zoom) {
  if (zoom < 16) return 9;
  if (zoom < 17) return 10;
  if (zoom < 18) return 11;
  if (zoom < 19) return 12;
  if (zoom < 20) return 13;
  return 14;
}

List<String> viewportCells(
  ({double minLat, double maxLat, double minLng, double maxLng}) bounds,
  int resolution, {
  double padding = 0.5,
}) {
  final latSpan = bounds.maxLat - bounds.minLat;
  final lngSpan = bounds.maxLng - bounds.minLng;

  final south = bounds.minLat - latSpan * padding;
  final north = bounds.maxLat + latSpan * padding;
  final west = bounds.minLng - lngSpan * padding;
  final east = bounds.maxLng + lngSpan * padding;

  final perimeter = [
    GeoCoord(lat: south, lon: west),
    GeoCoord(lat: north, lon: west),
    GeoCoord(lat: north, lon: east),
    GeoCoord(lat: south, lon: east),
  ];

  return _h3
      .polygonToCells(perimeter: perimeter, resolution: resolution)
      .map((index) => index.toRadixString(16))
      .toList();
}

({double lat, double lng}) cellCenter(String cellId) {
  final geo = _h3.cellToGeo(BigInt.parse('0x$cellId'));
  return (lat: geo.lat, lng: geo.lon);
}

/// Flat `[lat0, lng0, lat1, lng1, ...]` pairs in H3 vertex order — see
/// [FarCell.boundary] for the contract.
Float64List cellBoundary(String cellId) {
  final verts = _h3.cellToBoundary(BigInt.parse('0x$cellId'));
  final flat = Float64List(verts.length * 2);
  for (var i = 0; i < verts.length; i++) {
    flat[i * 2] = verts[i].lat;
    flat[i * 2 + 1] = verts[i].lon;
  }
  return flat;
}

String cellForPoint(double lat, double lng, int resolution) {
  return _h3
      .geoToCell(GeoCoord(lat: lat, lon: lng), resolution)
      .toRadixString(16);
}
