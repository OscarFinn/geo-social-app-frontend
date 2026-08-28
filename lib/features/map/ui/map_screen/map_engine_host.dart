/// The map screen's engine mount: [MapPatina] itself, the narrow
/// [MapEngineHandle] every collaborator reaches it through, and the pushes
/// that keep the engine's own surfaces — marker points, hulls, patina cells —
/// in step with the app's state.
library;

import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:map_patina/map_patina.dart';
import 'package:path_provider/path_provider.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart'
    show kInitialZoom;
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/observability/camera_log.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/core/observability/reload_probe.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import '../../clusters_provider.dart';
import '../../map_director_provider.dart';
import '../../map_fetch_provider.dart';
import '../../map_scene_provider.dart';
import './hulls_binding.dart';
import './marker_overlay.dart' show kMarkerAppearanceFadeDuration;
import './marker_overlay_model.dart';
import './patina_cells.dart';

// Injectable seam so tests can supply a fixed cache dir without touching
// path_provider's platform channel.
typedef CacheDirResolver = Future<String> Function();

/// Subdirectory name the engine's tile cache lives under, inside the
/// platform's application-cache directory (OS-clearable, unlike documents).
const _kMapCacheDirName = 'map_patina_tiles';

/// Default [CacheDirResolver]: the engine's own subdirectory under the
/// platform cache dir. Doesn't create it -- the native engine's own disk
/// cache does that itself on open (`std::fs::create_dir_all`), so this is a
/// pure path computation, no I/O beyond path_provider's own lookup.
Future<String> _defaultCacheDirResolver() async {
  final base = await getApplicationCacheDirectory();
  return '${base.path}/$_kMapCacheDirName';
}

/// The map's fresh-boot pose — London. Only ever applied to a truly
/// fresh first engine; a recreated engine resumes its own last pose instead
/// (see [MapPatinaState.initialPose]'s doc).
const _kInitialMapPose = MapPose(
  lng: -0.1278,
  lat: 51.5074,
  zoom: kInitialZoom,
  bearing: 0.0,
  pitch: 0.0,
);

/// Marker appearance fades a return may land within and still count as the
/// same marker flapping rather than genuine turnover. Five, so a marker that
/// comes back well after its own leave animation finished is still caught —
/// the tighter "came back mid-fade" reading is
/// [ReloadProbe.recordRejoinsWhileFading]'s. Measurement only. Tunable.
const int _kRejoinWindowFades = 5;

/// Whether [scene] resolves card content for [marker] — the same lookup
/// `marker_card.dart` makes, so what this calls "has content" is exactly what
/// the card calls "not a skeleton". Measurement only.
bool _hasCardContent(MapScene scene, SceneMarker marker) =>
    switch (marker.form) {
      PhotoMarker() => scene.photoImages.containsKey(marker.id),
      TextMarker() => scene.cardBodies.containsKey(marker.id),
    };

/// Feeds [reloadProbe] what one scene republish did to the cards on screen: a
/// marker that survived the republish but lost its content is a card dropping
/// back to its loading state in place, and a marker that joined or left is one
/// fading in or out. Debug-only, and it walks both marker lists, so it is
/// called behind [ReloadProbe.enabled] rather than checking inside.
/// Feeds [markerProfiler] the id turnover behind one engine marker-list
/// change. Walks both lists, so callers check `running` first.
void _recordEngineListChange(MapScene? previous, MapScene scene) {
  final before = {
    for (final m in previous?.markers ?? const <SceneMarker>[]) m.id,
  };
  final after = {for (final m in scene.markers) m.id};
  markerProfiler.recordEngineList(
    added: after.difference(before).length,
    removed: before.difference(after).length,
  );
}

void _recordMarkerChurn(MapScene previous, MapScene scene) {
  final before = {for (final m in previous.markers) m.id: m};
  final after = {for (final m in scene.markers) m.id: m};
  var regressed = 0;
  for (final entry in after.entries) {
    final was = before[entry.key];
    if (was == null) continue;
    if (_hasCardContent(previous, was) &&
        !_hasCardContent(scene, entry.value)) {
      regressed++;
    }
  }
  reloadProbe.recordSceneMarkerChurn(
    regressed: regressed,
    joined: after.keys.where((id) => !before.containsKey(id)).toSet(),
    left: before.keys.where((id) => !after.containsKey(id)).toSet(),
    rejoinWindow: kMarkerAppearanceFadeDuration * _kRejoinWindowFades,
  );
}

/// Reads and writes the mounted [MapPatinaState] through the key
/// [MapEngineHost] mounts it under, so nothing outside this library holds
/// that key. Every member answers null (or does nothing) while no state is
/// mounted, matching the engine's own behaviour with no live engine — a
/// caller never has to check first.
class MapEngineHandle {
  /// The marker overlay's projections source before [MapPatina] has mounted
  /// (the async cacheDir resolution gates that, see [MapEngineHost]) —
  /// always null, same content the overlay gets once a real engine exists
  /// but hasn't ticked yet.
  final _noProjections = ValueNotifier<MarkerProjection?>(null);

  final _key = GlobalKey<MapPatinaState>();

  /// Whether an engine state is mounted at all — the one distinction the
  /// null-answering members below can't make, and which a caller that would
  /// otherwise record a write it never attempted needs (see
  /// `DrillChoreographer`).
  bool get isLive => _key.currentState != null;

  /// The live camera pose — null before the state mounts, and before its
  /// first pose tick after that.
  MapPose? get pose => _key.currentState?.pose.value;

  /// This tick's pose and the ground quad the viewport covers, from one
  /// engine read. The engine publishes it ahead of the pose, so a pose-tick
  /// handler sampling this gets that tick's own value; an unmoved camera
  /// hands back the identical previous instance.
  MapView? get view => _key.currentState?.view.value;

  /// Per-tick and settle pose streams, for a caller that subscribes rather
  /// than samples. Null until the state mounts; both survive engine
  /// recreation once it has.
  ValueListenable<MapPose?>? get poseListenable => _key.currentState?.pose;
  ValueListenable<MapPose?>? get settledPoseListenable =>
      _key.currentState?.settledPose;

  /// The engine's own marker projections once it exists, and a permanently
  /// null stand-in until then — so the overlay binds to one listenable from
  /// its first frame and simply paints nothing until real projections
  /// arrive.
  ValueListenable<MarkerProjection?> get projections =>
      _key.currentState?.projections ?? _noProjections;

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

  /// Starts a decaying camera fling from explicit per-axis velocities, via
  /// [MapPatinaState.fling] — pan in screen px/s, bearing/pitch in deg/s,
  /// zoom in levels/s.
  int? fling({
    double panX = 0.0,
    double panY = 0.0,
    double bearing = 0.0,
    double zoom = 0.0,
    double pitch = 0.0,
  }) => _key.currentState?.fling(
    panX: panX,
    panY: panY,
    bearing: bearing,
    zoom: zoom,
    pitch: pitch,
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

  /// The content insets the camera centres against, via
  /// [MapPatinaState.setInsets].
  void setInsets(EdgeInsets insets) => _key.currentState?.setInsets(insets);

  /// Screen points to lng/lat pairs, via [MapPatinaState.unprojectPoints].
  Float64List? unprojectPoints(Float64List screenXy) =>
      _key.currentState?.unprojectPoints(screenXy);

  /// Solves (but does not apply) the pose framing [bounds] plus [cards] —
  /// see [MapPatinaState.cameraToFit].
  ({double lng, double lat, double zoom})? cameraToFit({
    required FitBounds bounds,
    List<FitCardBox> cards = const [],
    double padding = 0,
    EdgeInsets? insets,
    double? pitch,
  }) => _key.currentState?.cameraToFit(
    bounds: bounds,
    cards: cards,
    padding: padding,
    insets: insets,
    pitch: pitch,
  );

  void dispose() => _noProjections.dispose();
}

/// The location puck's two package-owned parts, for the caller's own [Stack]
/// — the puck is topmost map content, so it can't be nested inside this
/// library's own subtree. Empty until the engine state mounts: both stay
/// unmounted (rather than painted with a null handle) until then, matching
/// their own "nothing until the first fix" rule for the pre-attach gap too.
///
/// Cone under dot (adjacent entries — the cone is free to re-slot, even
/// engine-side, without an app-side change). Self-updating off
/// [MapPatinaState.locationPuckVertices]; the app only feeds `setLocation`
/// (see `MapLocationCoordinator`).
List<Widget> locationPuckLayers(MapEngineHandle engine) {
  final state = engine._key.currentState;
  if (state == null) return const [];
  return [LocationPuckCone(mapState: state), LocationPuckDot(mapState: state)];
}

/// Mounts the engine and owns every push into it.
///
/// The mount is gated on the async cache-dir resolution, so [MapPatinaState]
/// doesn't exist for the first frame or two; [onEngineAttached] is the one
/// moment it starts to, and everything that needs a live engine hangs off
/// that event rather than polling for it.
class MapEngineHost extends ConsumerStatefulWidget {
  const MapEngineHost({
    super.key,
    required this.engine,
    required this.hulls,
    required this.markerModel,
    required this.apiKey,
    required this.onTap,
    required this.onEngineAttached,
    this.cacheDirResolver,
    this.captureFrozen = false,
  });

  final MapEngineHandle engine;

  /// Pushes each scene's clusters/ghosts to the engine's native hull surface.
  /// Shared with the tap dispatcher, which resolves ground taps against the
  /// same pushes.
  final HullsBinding hulls;

  /// The overlay's content-cadence model: minted here on scene change, read
  /// by the engine mount (its marker points) and by the screen's own overlay.
  final ValueNotifier<MarkerOverlayModel> markerModel;

  final String apiKey;

  /// [MapPatina]'s own tap entry — the unlocked path of the screen's tap
  /// dispatch.
  final ValueChanged<Offset> onTap;

  /// Fired once, the first time [MapPatinaState] exists.
  final VoidCallback onEngineAttached;

  /// Test seam: overrides how the engine's tile cache directory is resolved.
  /// Null (production default) falls back to [_defaultCacheDirResolver].
  final CacheDirResolver? cacheDirResolver;

  /// Debug capture. While held, the marker scene stops being applied, so the
  /// map keeps exactly the markers it had at the moment of capture and the
  /// frozen view quad can be inspected from any camera position. Clustering,
  /// selection and fetching all keep running underneath — the freeze is at
  /// the renderer so nothing debug-only reaches the providers.
  final bool captureFrozen;

  @override
  ConsumerState<MapEngineHost> createState() => _MapEngineHostState();
}

class _MapEngineHostState extends ConsumerState<MapEngineHost> {
  /// Resolved once in [initState] -- the engine's tile cache directory,
  /// gating the [MapPatina] mount until it settles (see [build]).
  late final Future<String> _cacheDirFuture;

  /// Guards [_ensureEngineAttached] so the attach runs exactly once per
  /// widget lifetime, not once per engine (see that method's doc).
  bool _attached = false;

  final _subscriptions = <ProviderSubscription<Object?>>[];

  @override
  void initState() {
    super.initState();
    _cacheDirFuture = (widget.cacheDirResolver ?? _defaultCacheDirResolver)();
    final sceneSubscription = ref.listenManual(
      mapSceneProvider,
      _onSceneChanged,
    );
    // Pre-mask far cells, not the scene's disc-masked slice: patina renders
    // everywhere. The engine re-applies its own last-set cells across engine
    // recreation, so only a genuine change needs pushing here.
    final farCellsSubscription = ref.listenManual(
      mapDataProvider.select((s) => s.far),
      (_, far) {
        widget.engine._key.currentState?.setPatinaCells(patinaCellsFor(far));
      },
    );
    _subscriptions.addAll([sceneSubscription, farCellsSubscription]);
    _ensureEngineAttached();
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    super.dispose();
  }

  /// Runs the first-engine setup the moment [MapPatinaState] exists. The key's
  /// target isn't available on the first frame or two ([build] gates the mount
  /// on the async cache-dir resolution), so this re-arms itself via a
  /// post-frame callback until it is. The state survives engine recreation
  /// (backgrounding etc.) — so, unlike the engine pointer itself, this only
  /// ever needs to run once for the whole widget lifetime.
  void _ensureEngineAttached() {
    if (_attached) return;
    final state = widget.engine._key.currentState;
    if (state == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureEngineAttached();
      });
      return;
    }
    _attached = true;
    widget.onEngineAttached();
    // Far cells change only on a fetch, so a list that landed before this
    // state existed would never reach the engine on the watch alone.
    state.setPatinaCells(patinaCellsFor(ref.read(mapDataProvider).far));
    // The package hook stays unwired (and free) when neither consumer wants
    // it -- cameraLog.enabled is the same on/off switch main.dart's sink
    // wiring uses. The engine offers one hook, so when both want it they are
    // chained here rather than either taking it off the other.
    final toCameraLog = cameraLog.enabled;
    final toReloadProbe = reloadProbe.enabled;
    // Opt-in on the engine side too: the publish events are off unless a host
    // asks for them.
    if (toReloadProbe) MapPatinaState.debugEmitProjectionPublishes = true;
    if (toCameraLog || toReloadProbe) {
      state.onDiagnostics = (event, fields) {
        if (toCameraLog) cameraLog.recordEngine(event, fields);
        if (!toReloadProbe) return;
        switch (event) {
          case 'projection_publish':
            reloadProbe.recordEnginePublish(fields);
            reloadProbe.recordEngineEvent(event, fields);
          case 'wake':
          case 'sleep_veto':
            reloadProbe.recordEngineEvent(event, fields);
          case 'sleep':
            reloadProbe.recordEngineEvent(event, fields);
            // Sleep-stranding detector: the model MapEngineHost holds right
            // now is what a suppressed_ticking publish would have been
            // computed against, so this is the read that says whether it
            // ever actually reached the overlay before the engine went idle.
            final model = widget.markerModel.value;
            reloadProbe.recordSleep(
              hasMarkers: model.points.isNotEmpty,
              modelToken: model.points,
            );
        }
      };
    }
    // Feeds the stuck-card detector the only thing it can't see from the
    // paint pass: whether the camera actually moved between two frames.
    // Never removed -- the notifier belongs to the engine state, which is
    // torn down with this widget, and this runs once per widget lifetime.
    if (reloadProbe.enabled) {
      final poses = state.pose;
      poses.addListener(() {
        final pose = poses.value;
        if (pose == null) return;
        reloadProbe.recordPose(
          lng: pose.lng,
          lat: pose.lat,
          zoom: pose.zoom,
          bearing: pose.bearing,
          pitch: pose.pitch,
        );
      });
    }
  }

  /// Whether [scene]'s marker list is a transient empty rather than a real
  /// one, and so must not replace the set already on screen.
  ///
  /// A drill retarget changes the director's scope, flies the camera, and
  /// only later gets its own clusters back from the worker. In between,
  /// `clustersProvider` is still serving the level being left, so the scene's
  /// viewport cull and the preview selection both re-derive against a camera
  /// that has moved away from those clusters — and the marker list collapses
  /// to nothing for the whole window. Handing that empty on empties the
  /// engine's marker points, which makes it publish "place nothing" every
  /// tick until the new level lands.
  ///
  /// The rule is deliberately narrow: only an empty is held, only while the
  /// scope the clusters answer for is not the scope the director is on, and
  /// only over a set that is actually on screen. A non-empty list is real
  /// information whenever it arrives, and outside a transition an empty is
  /// the map genuinely having nothing on it and passes straight through.
  bool _holdsOutgoingMarkers(MapScene scene) {
    if (scene.markers.isNotEmpty) return false;
    if (widget.markerModel.value.entries.isEmpty) return false;
    return ref.read(mapDirectorProvider).drillScope !=
        ref.read(clustersProvider.notifier).servedDrillScope;
  }

  /// Mints the scene's overlay model and pushes its hulls — the two
  /// content updates that run on scene cadence rather than per frame.
  void _onSceneChanged(MapScene? previous, MapScene scene) {
    if (widget.captureFrozen) return;
    // The hulls below still go out while the markers hold: the map underneath
    // has to keep up with the camera even where the cards are covering a
    // transition.
    final held = _holdsOutgoingMarkers(scene);
    if (held) reloadProbe.recordMarkerHoldInTransition();
    if (!held) {
      // Guarded rather than folded into the recorders: the comparison walks
      // every marker, and it is measurement alone. Both take it — the profiler
      // is off unless MAP_LOG was defined at launch, and the reload probe has
      // to read this in a plain debug run.
      if (settleProfiler.enabled || reloadProbe.enabled) {
        final markersChanged = !listEquals(previous?.markers, scene.markers);
        settleProfiler.recordMarkerModelMint(markersChanged: markersChanged);
        reloadProbe.recordMarkerModelMint(markersChanged: markersChanged);
        if (reloadProbe.enabled && previous != null) {
          _recordMarkerChurn(previous, scene);
        }
      }
      final previousModel = widget.markerModel.value;
      final mintStopwatch = markerProfiler.running
          ? (Stopwatch()..start())
          : null;
      widget.markerModel.value = markerOverlayModelFor(
        scene,
        previous: previousModel,
      );
      if (mintStopwatch != null) {
        markerProfiler.recordSpan(
          SpanName.enginePublishMint,
          mintStopwatch.elapsedMicroseconds / 1000,
        );
      }
      if (reloadProbe.enabled) {
        final points = widget.markerModel.value.points;
        reloadProbe.recordModelMinted(token: points, isEmpty: points.isEmpty);
      }
      // The mint hands back the previous points buffer whenever the geometry
      // is unchanged, so a fresh instance is exactly the case where what the
      // engine projects each tick actually changed.
      if (markerProfiler.running &&
          !identical(previousModel.points, widget.markerModel.value.points)) {
        _recordEngineListChange(previous, scene);
      }
    }
    final state = widget.engine._key.currentState;
    if (state != null) {
      final hullsStopwatch = markerProfiler.running
          ? (Stopwatch()..start())
          : null;
      widget.hulls.apply(
        scene,
        setHulls: state.setHulls,
        setHullStyles: state.setHullStyles,
        opacity: ref.read(mapDirectorProvider).contentOpacity,
      );
      if (hullsStopwatch != null) {
        markerProfiler.recordSpan(
          SpanName.enginePublishHulls,
          hullsStopwatch.elapsedMicroseconds / 1000,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // cacheDir must be a resolved filesystem path before MapPatina can
    // construct (it's a required, non-nullable constructor param) so the slot
    // stays empty for the one platform-channel round trip path_provider takes
    // — invisible in practice.
    return FutureBuilder<String>(
      future: _cacheDirFuture,
      builder: (context, snapshot) {
        final cacheDir = snapshot.data;
        if (cacheDir == null) return const SizedBox.expand();
        return ValueListenableBuilder<MarkerOverlayModel>(
          valueListenable: widget.markerModel,
          builder: (_, model, _) => MapPatina(
            key: widget.engine._key,
            cacheDir: cacheDir,
            apiKey: widget.apiKey,
            markerPoints: model.points,
            initialPose: _kInitialMapPose,
            onTap: widget.onTap,
          ),
        );
      },
    );
  }
}
