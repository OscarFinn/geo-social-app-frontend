import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

// Injectable seam so tests can supply a fixed location without a plugin.
typedef LocationCurrentFn = Future<Position> Function();

final locationCurrentFnProvider = Provider<LocationCurrentFn>(
  (ref) =>
      () => Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      ),
  name: 'locationCurrentFn',
);
