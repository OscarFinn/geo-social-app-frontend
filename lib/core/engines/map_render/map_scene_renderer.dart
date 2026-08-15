import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart';
import 'package:geo_social/core/engines/map_render/hull_rings.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/scene_diff.dart';
import 'package:geo_social/core/observability/settle_profile.dart';

// ── GeoJsonSink ───────────────────────────────────────────────────────────────

abstract interface class GeoJsonSink {
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc);

  /// Registers [bytes] under the style image name [name] (an `addImage`
  /// call). The plugin has no `removeImage`, so a name registered here holds
  /// its bytes for the rest of the session.
  Future<void> addImage(String name, Uint8List bytes);
}

// ── MapSceneRenderer ──────────────────────────────────────────────────────────

class MapSceneRenderer {
  MapSceneRenderer(
    this._sink, {
    this.hullRingStepFraction = kDefaultHullRingStepFraction,
    this.hullRingOuterColor = const ui.Color(0xFF0072A1),
    this.hullRingInnerColor = const ui.Color(0xFF00A17F),
    this.hullRingSpanBands = kDefaultHullRingSpanBands,
  });

  final GeoJsonSink _sink;

  // patina-migration: cluster hulls/rings paint through the engine's native
  // hull surface now (hulls_binding.dart's HullsBinding), not this GeoJSON
  // pipeline — these four fields are unread by _send, kept as constructor
  // parameters for the callers that still construct this renderer.
  final double hullRingStepFraction;
  final ui.Color hullRingOuterColor;
  final ui.Color hullRingInnerColor;
  final int hullRingSpanBands;

  // Per-source applied state — updated after each successful send so a
  // partial failure leaves the next diff correct for the sources that did land.
  List<FarCell> _appliedFar = const [];
  double? _appliedPinLat;
  double? _appliedPinLng;
  double? _appliedPinAnchorLat;
  double? _appliedPinAnchorLng;

  // Latest-wins queue — a second apply() arriving mid-send is held in
  // _pending and dispatched after the in-flight send finishes.
  MapScene? _pending;
  bool _busy = false;

  Future<void> apply(MapScene next) async {
    _pending = next;
    if (_busy) return;
    _busy = true;
    try {
      while (_pending != null) {
        final scene = _pending!;
        _pending = null;
        await _send(scene);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _send(MapScene scene) async {
    if (!farSame(scene.far, _appliedFar)) {
      await _publish(
        kFarSource,
        () => scene.far.isEmpty
            ? emptyFc()
            : featureCollection([for (final c in scene.far) farFeature(c)]),
      );
      _appliedFar = scene.far;
    }

    if (scene.pinLat != _appliedPinLat || scene.pinLng != _appliedPinLng) {
      await _publish(
        kPinSource,
        () => scene.pinLat == null || scene.pinLng == null
            ? emptyFc()
            : featureCollection([pinFeature(scene.pinLat!, scene.pinLng!)]),
      );
      _appliedPinLat = scene.pinLat;
      _appliedPinLng = scene.pinLng;
    }

    if (scene.pinAnchorLat != _appliedPinAnchorLat ||
        scene.pinAnchorLng != _appliedPinAnchorLng) {
      await _publish(
        kPinRadiusSource,
        () => scene.pinAnchorLat == null || scene.pinAnchorLng == null
            ? emptyFc()
            : featureCollection([
                pinRadiusFeature(scene.pinAnchorLat!, scene.pinAnchorLng!),
              ]),
      );
      _appliedPinAnchorLat = scene.pinAnchorLat;
      _appliedPinAnchorLng = scene.pinAnchorLng;
    }
  }

  /// Every `setGeoJson` call funnels through here so [build]'s cost — the
  /// list comprehension plus `featureCollection` wrap — is timed per source
  /// id from one place rather than at each call site.
  Future<void> _publish(
    String sourceId,
    Map<String, dynamic> Function() build,
  ) {
    if (!settleProfiler.enabled) return _sink.setGeoJson(sourceId, build());
    final stopwatch = Stopwatch()..start();
    final fc = build();
    stopwatch.stop();
    settleProfiler.recordFeatureBuild(
      sourceId: sourceId,
      durationMs: stopwatch.elapsedMicroseconds / 1000,
    );
    return _sink.setGeoJson(sourceId, fc);
  }
}
