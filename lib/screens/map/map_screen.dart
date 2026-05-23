import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

class MapScreen extends StatelessWidget {
  const MapScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final styleUrl =
        'https://api.maptiler.com/maps/streets-v2/style.json?key=$apiKey';

    return Scaffold(
      key: const Key('map-screen'),
      body: MapLibreMap(
        styleString: styleUrl,
        initialCameraPosition: const CameraPosition(
          target: LatLng(51.5074, -0.1278),
          zoom: 14,
          tilt: 45,
        ),
        trackCameraPosition: true,
      ),
    );
  }
}
