/// Regression net for the map screen's decomposition seams: one scripted run
/// through the panel, detent, focus, drill and compose transitions, asserting
/// that no step raises.
///
/// The screen's side-effect listeners live in five places now (the shell, the
/// camera driver and its drill choreographer, the engine host, the placement
/// surface, the sheet host) and several of them write providers from inside
/// one another's callbacks. Nothing here asserts on camera or layout — the
/// dedicated suites own that; this only pins that driving the real tree
/// through the whole grammar raises nothing.
library;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/drill_focal_provider.dart';
import 'package:geo_social/features/map/location_current_fn_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/map_focus_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/map/ui/map_screen/panel_sheet_host.dart';
import 'package:geo_social/features/map/ui/map_screen/pin_placement_surface.dart';
import 'package:geo_social/features/map/ui/map_screen/test_hooks.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';

import '../../../../support/fixtures.dart';
import '../../../../support/pump_map_patina.dart';

class _NullMapApi implements MapApi {
  static final _header = MapWireHeader(
    version: 4,
    baseLat: 0,
    baseLng: 0,
    baseTime: 0,
    latScale: 1,
    lngScale: 1,
  );

  @override
  Future<MapResult> getMap({
    required double lat,
    required double lng,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  }) async => MapResult(
    header: _header,
    near: NearPointColumns.empty,
    far: const [],
    payloadBytes: 0,
  );

  @override
  Future<MapDeltaResult> getMapDelta({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  }) async => MapDeltaResult(
    header: _header,
    near: NearPointColumns.empty,
    payloadBytes: 0,
  );

  @override
  Future<MapStatsResult> getMapStats({
    required double lat,
    required double lng,
    required DateTime since,
  }) async => const MapStatsResult(baseTime: 0, payloadBytes: 0);

  @override
  Future<MapDeltaResult> getFriendResync({
    required String userId,
    required double lat,
    required double lng,
  }) async => MapDeltaResult(
    header: _header,
    near: NearPointColumns.empty,
    payloadBytes: 0,
  );
}

/// Resolves every requested id to a text-only post. The drill has to render a
/// real list for its focal-post rule to publish anything, and a focal post
/// that stays null makes the whole focus half of this grammar a no-op — the
/// gap that let the drill's dispose-time focal clear go untested.
class _MemberPostsApi implements PostsPagedApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => (
    [for (final id in ids) buildPost(id: id, body: 'body $id')],
    const <String, PostStats>{},
  );
}

Position _pos(double lat, double lng) => Position(
  latitude: lat,
  longitude: lng,
  timestamp: DateTime.now(),
  accuracy: 5,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

const _clusterEntry = ClusterEntry(
  leaderId: 'c1',
  memberIds: ['c1-1', 'c1-2'],
  lat: 51.5,
  lng: -0.15,
  leaderLat: 51.5,
  leaderLng: -0.15,
  centroidLat: 51.5,
  centroidLng: -0.15,
  extentMetres: 90,
);

const _postDetailEntry = PostDetailEntry(
  postId: 'c1-1',
  siblingIds: ['c1-1', 'c1-2'],
  lat: 51.5,
  lng: -0.15,
  hasPhoto: false,
);

/// Long enough to cover the screen's camera ease and the sheet's own 250ms
/// animation, so a step's deferred work lands before the next one starts.
const _stepSettle = Duration(milliseconds: 400);

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('the whole transition grammar runs without raising', (
    tester,
  ) async {
    // Portrait: post detail's content detent derives its fraction from screen
    // width, and the tester's default landscape surface would make it the
    // largest of the four, breaking the sheet's ascending-snap invariant.
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer(
      overrides: [
        mapApiProvider.overrideWithValue(_NullMapApi()),
        networkHealthProbeProvider.overrideWithValue(
          () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
        ),
        locationProvider.overrideWith((ref) => Stream.value(_pos(51.5, -0.15))),
        locationCurrentFnProvider.overrideWithValue(
          () async => _pos(51.5, -0.15),
        ),
        postsPagedApiProvider.overrideWithValue(_MemberPostsApi()),
      ],
    );
    addTearDown(container.dispose);

    MapScreenTestHooks? hooks;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: MapScreen(
            cacheDirResolver: () async => 'test-cache-dir',
            onTestHooksReady: (ready) => hooks = ready,
          ),
        ),
      ),
    );
    await tester.pump();
    await attachMapPatinaEngine(tester);

    // Both surfaces listen to mapDirectorProvider, and the placement surface's
    // reaction has to resolve before the sheet host's. Each registers at
    // mount, and a Stack mounts its children in list order — so their order in
    // this Stack *is* the order those two listeners run in.
    final screenStack = tester.widget<Stack>(
      find
          .descendant(
            of: find.byKey(const Key('map-screen')),
            matching: find.byType(Stack),
          )
          .first,
    );
    int stackIndexOf(Type hosted) => screenStack.children.indexWhere(
      (child) => child is Positioned && child.child.runtimeType == hosted,
    );
    expect(stackIndexOf(PinPlacementSurface), isNonNegative);
    expect(
      stackIndexOf(PinPlacementSurface),
      lessThan(stackIndexOf(PanelSheetHost)),
    );

    final failures = <String>[];
    Future<void> step(String name, Future<void> Function() run) async {
      await run();
      await tester.pump();
      await tester.pump(_stepSettle);
      final raised = tester.takeException();
      if (raised != null) failures.add('$name -> $raised');
    }

    final stack = container.read(panelStackProvider.notifier);

    await step('push cluster entry', () async => stack.push(_clusterEntry));
    await step('settle to medium', () async => hooks?.settleToMedium());
    await step(
      'request large detent',
      () async => container
          .read(panelDetentRequestProvider.notifier)
          .request(PanelDetent.large),
    );
    await step(
      'focus move',
      () async => container
          .read(mapFocusProvider.notifier)
          .centreOnPosition(51.503, -0.153, extentMetres: 140),
    );
    // The drill's list has to have made a post focal before the steps that
    // tear it down mean anything: a focal id that is already null makes the
    // list's dispose-time clear a no-op that notifies nobody, and the
    // coordinator's own reactions never run at all.
    expect(
      container.read(focalPostProvider).current,
      isNotNull,
      reason: 'the drill list never published a focal post',
    );

    await step('push post detail', () async => stack.push(_postDetailEntry));
    await step('pop post detail', () async => stack.pop());
    // Swapping drill roots in quick succession, the way a run of ghost-cluster
    // taps does: each swap resets the coordinator while the previous level's
    // rest timer and focal publish are still in flight.
    for (final seed in ['c2', 'c3']) {
      await step(
        'transfer drill root to $seed',
        () async => stack.replaceDrillRoot(
          ClusterEntry(
            leaderId: seed,
            memberIds: ['$seed-1', '$seed-2'],
            lat: 51.5,
            lng: -0.15,
            leaderLat: 51.5,
            leaderLng: -0.15,
            centroidLat: 51.5,
            centroidLng: -0.15,
            extentMetres: 90,
          ),
        ),
      );
    }
    await step('pop drill', () async => stack.pop());
    await step(
      'open pin placement',
      () async => tester.tap(find.byKey(const Key('fab-create'))),
    );
    await step(
      'open compose panel',
      () async => tester.tap(find.byKey(const Key('pin-create-post'))),
    );
    await step('adjust pin', () async => stack.pop());
    await step(
      'cancel placement',
      () async => tester.tap(find.byKey(const Key('pin-cancel'))),
    );

    expect(hooks, isNotNull, reason: 'the engine never attached');
    expect(failures, isEmpty, reason: failures.join('\n'));

    // Unmount here rather than leaving it to the next test's setup, and pump
    // past the drill-focal debounce so no timer outlives this test.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: kFocalMarkerRestMs));
  });
}
