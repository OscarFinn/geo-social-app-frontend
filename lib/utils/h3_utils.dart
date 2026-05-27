import 'package:h3_flutter/h3_flutter.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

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
  LatLngBounds bounds,
  int resolution, {
  double padding = 0.5,
}) {
  final latSpan = bounds.northeast.latitude - bounds.southwest.latitude;
  final lngSpan = bounds.northeast.longitude - bounds.southwest.longitude;

  final south = bounds.southwest.latitude - latSpan * padding;
  final north = bounds.northeast.latitude + latSpan * padding;
  final west = bounds.southwest.longitude - lngSpan * padding;
  final east = bounds.northeast.longitude + lngSpan * padding;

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

LatLng cellCenter(String cellId) {
  final geo = _h3.cellToGeo(BigInt.parse('0x$cellId'));
  return LatLng(geo.lat, geo.lon);
}

String cellForPoint(double lat, double lng, int resolution) {
  return _h3
      .geoToCell(GeoCoord(lat: lat, lon: lng), resolution)
      .toRadixString(16);
}
