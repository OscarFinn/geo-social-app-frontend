import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

const _centralLondon = LatLng(51.5074, -0.1278);
const _initialZoom = 15.0;

class MapScreen extends StatelessWidget {
  const MapScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('map-screen'),
      body: FlutterMap(
        options: const MapOptions(
          initialCenter: _centralLondon,
          initialZoom: _initialZoom,
        ),
        children: [
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.geosocial.geo_social',
          ),
        ],

      ),
    );
  }
}
