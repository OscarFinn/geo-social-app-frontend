/// Record of the cluster-drill camera's tap and fit decisions -- opt-in via
/// the same `MAP_LOG` define as the settle samples (`kMapLog`,
/// `settle_profile.dart`), not always-on. The file channel that persists it
/// lives in `map_log_file.dart`.
library;

import 'settle_profile.dart';

/// One drill camera event per `recordX` call, hung off [onEvent] as a plain
/// JSON map rather than accumulated -- there is no summary to fold these
/// into, only a timeline. Every method no-ops when [enabled] is false, so
/// call sites need no guard of their own.
class CameraLog {
  CameraLog({this.enabled = kMapLog});

  final bool enabled;

  /// Called with each event's JSON map -- the file channel's attach point
  /// (see `map_log_file.dart`). Mutable like `settleProfiler`: bootstrap
  /// wires it once, and a test that swaps in its own [CameraLog] is
  /// unaffected.
  void Function(Map<String, Object?>)? onEvent;

  /// Called with each [recordEngine] event's JSON map -- a separate sink
  /// from [onEvent] so the file channel can tag these lines apart (see
  /// `map_log_file.dart`'s `receiveEngine`). Same wiring convention as
  /// [onEvent]: bootstrap sets it once.
  void Function(Map<String, Object?>)? onEngineEvent;

  void recordDrillTap({
    required String kind,
    required String leaderId,
    required int memberCount,
    double? poseLat,
    double? poseLng,
    double? poseZoom,
    double? poseBearing,
    double? posePitch,
  }) {
    if (!enabled) return;
    _emit('drill_tap', {
      'kind': kind,
      'leaderId': leaderId,
      'memberCount': memberCount,
      'poseLat': poseLat,
      'poseLng': poseLng,
      'poseZoom': poseZoom,
      'poseBearing': poseBearing,
      'posePitch': posePitch,
    });
  }

  void recordDrillTrigScope({
    required String? prevSeedId,
    required String? nextSeedId,
    required bool landed,
  }) {
    if (!enabled) return;
    _emit('drill_trig_scope', {
      'prevSeedId': prevSeedId,
      'nextSeedId': nextSeedId,
      'landed': landed,
    });
  }

  void recordDrillTrigClusters({
    required int clusterCount,
    required bool hasDrillScope,
    required bool landed,
    required bool settled,
  }) {
    if (!enabled) return;
    _emit('drill_trig_clusters', {
      'clusterCount': clusterCount,
      'hasDrillScope': hasDrillScope,
      'landed': landed,
      'settled': settled,
    });
  }

  /// [fitLat]/[fitLng]/[fitZoom]/[status] are null together: a refused fit
  /// never reaches the engine write that would produce a status.
  void recordDrillFit({
    required String stage,
    required double minLng,
    required double minLat,
    required double maxLng,
    required double maxLat,
    required int cardCount,
    int? liveHulls,
    int? ghostHulls,
    required double insetTop,
    required double insetRight,
    required double insetBottom,
    required double insetLeft,
    required bool settled,
    double? fitLat,
    double? fitLng,
    double? fitZoom,
    int? status,
  }) {
    if (!enabled) return;
    _emit('drill_fit', {
      'stage': stage,
      'minLng': minLng,
      'minLat': minLat,
      'maxLng': maxLng,
      'maxLat': maxLat,
      'cardCount': cardCount,
      'liveHulls': liveHulls,
      'ghostHulls': ghostHulls,
      'insetTop': insetTop,
      'insetRight': insetRight,
      'insetBottom': insetBottom,
      'insetLeft': insetLeft,
      'settled': settled,
      'fitLat': fitLat,
      'fitLng': fitLng,
      'fitZoom': fitZoom,
      'status': status,
    });
  }

  /// [deltaLat]/[deltaLng]/[deltaZoom] are null when no fit has been
  /// requested yet this drill.
  void recordDrillSettle({
    required double poseLat,
    required double poseLng,
    required double poseZoom,
    String? requestedStage,
    double? deltaLat,
    double? deltaLng,
    double? deltaZoom,
  }) {
    if (!enabled) return;
    _emit('drill_settle', {
      'poseLat': poseLat,
      'poseLng': poseLng,
      'poseZoom': poseZoom,
      'requestedStage': requestedStage,
      'deltaLat': deltaLat,
      'deltaLng': deltaLng,
      'deltaZoom': deltaZoom,
    });
  }

  /// [prevLat]/[prevLng]/[prevZoom]/[prevBearing]/[prevPitch] are the pose
  /// [_onPoseChanged] last saw before this flip; [deltaLat]/[deltaLng]/
  /// [deltaZoom]/[deltaBearing]/[deltaPitch] are new-minus-previous, carried
  /// alongside rather than left for a reader to recompute.
  void recordCameraBusy({
    required double prevLat,
    required double prevLng,
    required double prevZoom,
    required double prevBearing,
    required double prevPitch,
    required double poseLat,
    required double poseLng,
    required double poseZoom,
    required double poseBearing,
    required double posePitch,
    required double deltaLat,
    required double deltaLng,
    required double deltaZoom,
    required double deltaBearing,
    required double deltaPitch,
  }) {
    if (!enabled) return;
    _emit('camera_busy', {
      'prevLat': prevLat,
      'prevLng': prevLng,
      'prevZoom': prevZoom,
      'prevBearing': prevBearing,
      'prevPitch': prevPitch,
      'poseLat': poseLat,
      'poseLng': poseLng,
      'poseZoom': poseZoom,
      'poseBearing': poseBearing,
      'posePitch': posePitch,
      'deltaLat': deltaLat,
      'deltaLng': deltaLng,
      'deltaZoom': deltaZoom,
      'deltaBearing': deltaBearing,
      'deltaPitch': deltaPitch,
    });
  }

  /// Pass-through for [MapPatinaState.onDiagnostics] events -- [event] and
  /// [fields] are the engine's own vocabulary, forwarded verbatim onto
  /// [onEngineEvent] rather than folded into this class's own event shape.
  void recordEngine(String event, Map<String, Object?> fields) {
    if (!enabled) return;
    _emitTo(onEngineEvent, event, fields);
  }

  void _emit(String event, Map<String, Object?> fields) =>
      _emitTo(onEvent, event, fields);

  void _emitTo(
    void Function(Map<String, Object?>)? sink,
    String event,
    Map<String, Object?> fields,
  ) {
    sink?.call({
      'event': event,
      'ts': DateTime.now().toIso8601String(),
      ...fields,
    });
  }
}

/// Shared instance every instrumented call site feeds -- mirrors
/// `settleProfiler`/`drillProfiler` (`settle_profile.dart`/
/// `drill_profile.dart`).
CameraLog cameraLog = CameraLog();
