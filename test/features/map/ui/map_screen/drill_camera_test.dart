/// A drill reframes the camera; it must not re-aim it.
///
/// Opening a cluster drill used to ease bearing and pitch to zero and restore
/// both on close, which read on device as a disorienting spin. The rule now:
/// **a drill never writes bearing**, in either direction. Whether it flattens
/// pitch is [kDrillFlattensPitch]'s call, so the assertions here derive from
/// that constant rather than restating its current value.
library;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:map_patina/testing.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/drill_choreographer.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';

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

class _EmptyPagedPostsApi implements PostsPagedApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => (const <Post>[], const <String, PostStats>{});
}

class _FakePreviewSelectionNotifier extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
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

ClusterEntry _drill(String leaderId) => ClusterEntry(
  leaderId: leaderId,
  memberIds: ['$leaderId-1', '$leaderId-2'],
  lat: 51.5,
  lng: -0.15,
  leaderLat: 51.5,
  leaderLng: -0.15,
  centroidLat: 51.5,
  centroidLng: -0.15,
  extentMetres: 90,
);

/// Long enough to cover the drill's own camera ease, so a late write would
/// still be recorded before the assertion.
const _kCameraEase = Duration(milliseconds: 400);

const _kPostDetail = PostDetailEntry(
  postId: 'a-1',
  siblingIds: ['a-1', 'a-2'],
  lat: 51.5,
  lng: -0.15,
  hasPhoto: false,
);

Future<ProviderContainer> _pumpMapScreen(WidgetTester tester) async {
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
      clusterPreviewSelectionProvider.overrideWith(
        () => _FakePreviewSelectionNotifier(),
      ),
      postsPagedApiProvider.overrideWithValue(_EmptyPagedPostsApi()),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: MapScreen(cacheDirResolver: () async => 'test-cache-dir'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  List<RecordedCall> cameraWrites(RecordingMapBindings b) =>
      b.calls.where((c) => c.method == 'mapSetCamera').toList();

  testWidgets('opening and closing a drill never writes bearing', (
    tester,
  ) async {
    final container = await _pumpMapScreen(tester);
    final bindings = RecordingMapBindings();
    await attachMapPatinaEngine(tester, bindings: bindings);
    bindings.calls.clear();

    final stack = container.read(panelStackProvider.notifier);
    stack.push(_drill('a'));
    await tester.pumpAndSettle();
    stack.pop();
    await tester.pumpAndSettle();

    final bearingWrites = cameraWrites(
      bindings,
    ).where((c) => c.args['bearing'] != null);
    expect(
      bearingWrites,
      isEmpty,
      reason: 'a drill reframes the camera; it must never re-aim it',
    );
  });

  testWidgets('pitch is written only when the drill flattens it', (
    tester,
  ) async {
    final container = await _pumpMapScreen(tester);
    final bindings = RecordingMapBindings();
    await attachMapPatinaEngine(tester, bindings: bindings);
    bindings.calls.clear();

    final stack = container.read(panelStackProvider.notifier);
    stack.push(_drill('a'));
    await tester.pumpAndSettle();

    final pitchWrites = cameraWrites(
      bindings,
    ).where((c) => c.args['pitch'] != null);
    expect(
      pitchWrites.isNotEmpty,
      kDrillFlattensPitch,
      reason:
          'the flatten is $kDrillFlattensPitch, so pitch writes should '
          'be ${kDrillFlattensPitch ? "present" : "absent"}',
    );
  });

  testWidgets('a post detail pushed over a drill moves no angle', (
    tester,
  ) async {
    final container = await _pumpMapScreen(tester);
    final bindings = RecordingMapBindings();
    await attachMapPatinaEngine(tester, bindings: bindings);

    final stack = container.read(panelStackProvider.notifier);
    stack.push(_drill('a'));
    await tester.pumpAndSettle();
    // The drill is still open underneath — the camera has already taken its
    // pose for it and must not take another.
    bindings.calls.clear();
    stack.push(_kPostDetail);
    // Not pumpAndSettle: the post-detail panel's loading skeleton animates
    // indefinitely. The camera writes under test land on the push itself.
    await tester.pump();
    await tester.pump(_kCameraEase);

    final angleWrites = cameraWrites(
      bindings,
    ).where((c) => c.args['bearing'] != null || c.args['pitch'] != null);
    expect(
      angleWrites,
      isEmpty,
      reason:
          'the drill did not open or close here, so neither angle may move — '
          'keying on the top entry alone would read this as a close',
    );
  });
}
