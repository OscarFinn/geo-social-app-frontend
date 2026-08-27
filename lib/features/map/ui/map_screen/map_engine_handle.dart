/// The map screen's engine surface, handed to the plain classes the screen
/// delegates to so none of them holds the [MapPatina] [GlobalKey] itself.
library;

import 'dart:typed_data' show Float64List;

import 'package:flutter/widgets.dart' show GlobalKey;
import 'package:map_patina/map_patina.dart';

/// Reads and writes the mounted [MapPatinaState] through the screen's key.
/// Every member answers null (or does nothing) while no state is mounted,
/// matching the engine's own behaviour with no live engine — a caller never
/// has to check first.
class MapEngineHandle {
  MapEngineHandle(this._key);

  final GlobalKey<MapPatinaState> _key;

  /// The live camera pose — null before the state mounts, and before its
  /// first pose tick after that.
  MapPose? get pose => _key.currentState?.pose.value;

  /// Partial camera write, forwarded to [MapPatinaState.setCamera].
  int? setCamera({
    double? lng,
    double? lat,
    double? zoom,
    double? bearing,
    double? pitch,
    required Duration? ease,
  }) => _key.currentState?.setCamera(
    lng: lng,
    lat: lat,
    zoom: zoom,
    bearing: bearing,
    pitch: pitch,
    ease: ease,
  );

  /// Forwards one location fix to [MapPatinaState.setLocation].
  void setLocation({
    required double lng,
    required double lat,
    required double accuracyM,
    double? headingDeg,
  }) => _key.currentState?.setLocation(
    lng: lng,
    lat: lat,
    accuracyM: accuracyM,
    headingDeg: headingDeg,
  );

  /// Screen points to lng/lat pairs, via [MapPatinaState.unprojectPoints].
  Float64List? unprojectPoints(Float64List screenXy) =>
      _key.currentState?.unprojectPoints(screenXy);
}
