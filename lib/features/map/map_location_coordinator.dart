/// The map screen's location writes: feeding fixes to the engine, the
/// one-shot centre-on-user, the recentre control, and the fresh fix pin
/// placement opens against.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import 'package:geo_social/core/location/location_provider.dart';
import './location_current_fn_provider.dart';
import './ui/map_screen/map_engine_handle.dart';

/// How long a one-shot fix request may run before the last streamed fix is
/// used instead. Tunable.
const _kCurrentFixTimeout = Duration(seconds: 5);

/// Zoom the first fix centres the map at. Tunable.
const _kCentreOnUserZoom = 14.0;

class MapLocationCoordinator {
  /// [_cameraEase] is the ease every camera write here takes — the map
  /// screen's own tunable, so its browse moves and these read alike.
  MapLocationCoordinator(this._engine, this._ref, this._cameraEase);

  final MapEngineHandle _engine;
  final WidgetRef _ref;
  final Duration _cameraEase;

  bool _hasCentredOnUser = false;

  /// One [locationProvider] fix: the first one also centres the camera.
  void onFix(Position position) {
    maybeCentreOnUser();
    _feedEngine(position);
  }

  /// Centres the camera on the user's last known location once a live pose
  /// and a location fix are both available, whichever lands second. Also
  /// called on every pose tick, since either can be the one still missing.
  /// [_hasCentredOnUser] is a one-shot latch: once it fires, nothing here
  /// touches the camera again, so any panning the user does afterwards
  /// stands.
  void maybeCentreOnUser() {
    if (_hasCentredOnUser) return;
    if (_engine.pose == null) return;
    final pos = _ref.read(locationProvider).value;
    if (pos == null) return;
    _hasCentredOnUser = true;
    _engine.setCamera(
      lng: pos.longitude,
      lat: pos.latitude,
      zoom: _kCentreOnUserZoom,
      ease: _cameraEase,
    );
  }

  /// Recentre control: eases to the last streamed fix, zoom untouched.
  void recentre() {
    final position = _ref.read(locationProvider).value;
    if (position == null) return;
    _engine.setCamera(
      lng: position.longitude,
      lat: position.latitude,
      ease: _cameraEase,
    );
  }

  /// A fresh high-accuracy fix for a caller that can't act on a stale one
  /// (pin placement), falling back to the last streamed fix when the
  /// platform call fails or outruns [_kCurrentFixTimeout]. Null when neither
  /// answers.
  Future<Position?> currentFixOrLast() async {
    try {
      final getFn = _ref.read(locationCurrentFnProvider);
      return await getFn().timeout(_kCurrentFixTimeout);
    } catch (_) {
      return _ref.read(locationProvider).value;
    }
  }

  /// Feeds one fix to the engine -- the accuracy circle it draws and the
  /// puck's own screen point both follow from here. [Position.heading] only
  /// means anything in motion and reads negative/invalid at rest, so an
  /// invalid value crosses as no heading rather than a bogus cone direction.
  /// Never cleared: the last fix stands even if the stream errors or the app
  /// loses a fix, same as [recentre]'s own read of [locationProvider].
  void _feedEngine(Position position) {
    final heading = position.heading;
    _engine.setLocation(
      lng: position.longitude,
      lat: position.latitude,
      accuracyM: position.accuracy,
      headingDeg: heading.isFinite && heading >= 0 ? heading : null,
    );
  }
}
