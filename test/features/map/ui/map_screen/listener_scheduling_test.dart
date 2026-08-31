/// The map screen's side-effect listeners must never leave a provider
/// rebuilt twice inside one Riverpod refresh pass.
///
/// Riverpod's debug scheduler throws `Tried to rebuild ... multiple times in
/// the same frame` from `ProviderScheduler.debugNotifyDidBuild`,
/// and only while a refresh pass is running. The throw escapes
/// `_performRefresh` uncaught, which leaves the scheduler's per-pass set
/// non-null for the rest of the session — from then on *any* second build of
/// *any* provider throws the same error at whatever site forced the flush,
/// which is why the fault surfaces at widget build sites rather than where
/// it was caused. These two sequences are the shapes that produced it on
/// device: a panel push whose choreography moves focus in the same frame,
/// and a media-cache fetch completion landing with a selection-driven
/// rebuild of the engine host.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/cluster_snippets_provider.dart';
import 'package:geo_social/features/map/cluster_thumbnail_provider.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/map_focus_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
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
  }) async =>
      MapResult(header: _header, near: _near, far: const [], payloadBytes: 0);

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
  }) async => MapDeltaResult(header: _header, near: _near, payloadBytes: 0);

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
  }) async => MapDeltaResult(header: _header, near: _near, payloadBytes: 0);
}

/// The point set the media cache prunes its bitmaps against — every seed the
/// selection below uses has to be in it, or `composeImages` forgets it again
/// before anything can be decoded.
final _near = NearPointColumns(
  ids: const ['s1', 's2'],
  lats: Float64List.fromList(const [51.5, 51.5004]),
  lngs: Float64List.fromList(const [-0.15, -0.1504]),
  scores: Int32List(2),
  publishedAtTimestamps: Int64List.fromList([
    for (var i = 0; i < 2; i++) DateTime.utc(2026).millisecondsSinceEpoch,
  ]),
  flags: Uint8List(2),
);

class _EmptyPagedPostsApi implements PostsPagedApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => (const <Post>[], const <String, PostStats>{});
}

/// Hands back a future the test completes by hand, so a snippet round can be
/// landed at a chosen moment rather than whenever the event loop gets to it.
class _GatedSnippetsApi implements ClusterSnippetsApi {
  final rounds = <Completer<List<Post>>>[];

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async {
    final completer = Completer<List<Post>>();
    rounds.add(completer);
    return (await completer.future, const <String, PostStats>{});
  }
}

/// Serves one real, decodable image for every key, so the cache's decode and
/// its once-per-frame publish flush both actually run.
class _PngThumbnailApi implements ClusterThumbnailApi {
  _PngThumbnailApi(this.bytes);
  final Uint8List bytes;

  @override
  Future<Uint8List> fetchBytes(SignedMedia media, MediaVariant variant) async =>
      bytes;
}

/// Preview selection under the test's control — the real notifier derives it
/// from camera settles, which is not the input under test here.
class _ScriptedSelectionNotifier extends ClusterPreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => _value;
  List<MarkerCluster> _value = const [];
  void set(List<MarkerCluster> value) => state = _value = value;
}

MarkerCluster _cluster(
  String leaderId, {
  double lat = 51.5,
  double lng = -0.15,
}) => MarkerCluster(
  leader: NearPoint(
    id: leaderId,
    lat: lat,
    lng: lng,
    score: 0,
    publishedAt: DateTime.utc(2026),
    visibility: Visibility.public,
    isFriend: false,
    isOwn: false,
    postType: PostType.camera,
  ),
  count: 2,
  radiusMetres: 40,
  spread: 10,
  memberIds: ['$leaderId-1', '$leaderId-2'],
  hull: [
    (lat: lat - 0.0004, lng: lng - 0.0004),
    (lat: lat + 0.0004, lng: lng - 0.0004),
    (lat: lat + 0.0004, lng: lng + 0.0004),
    (lat: lat - 0.0004, lng: lng + 0.0004),
  ],
  centroid: (lat: lat, lng: lng),
);

Post _photoPost(String id) =>
    buildPost(id: id, postType: PostType.camera, image: media('$id.webp'));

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

Future<Uint8List> _solidPng() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 8, 8),
    ui.Paint()..color = const ui.Color(0xFF3366AA),
  );
  final image = await recorder.endRecording().toImage(8, 8);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

const _drillEntry = ClusterEntry(
  leaderId: 's1',
  memberIds: ['s1-1', 's1-2'],
  lat: 51.5,
  lng: -0.15,
  leaderLat: 51.5,
  leaderLng: -0.15,
  centroidLat: 51.5,
  centroidLng: -0.15,
  extentMetres: 90,
);

void main() {
  /// Encoded once here, not inside a `testWidgets` body: `toByteData` needs a
  /// real event loop, which the widget tester's fake clock never gives it.
  late Uint8List pngBytes;

  setUpAll(() async {
    await dotenv.load(fileName: '.env');
    pngBytes = await _solidPng();
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  ProviderContainer buildContainer({
    ClusterSnippetsApi? snippetsApi,
    ClusterThumbnailApi? thumbnailApi,
    ClusterPreviewSelectionNotifier Function()? selection,
  }) {
    final container = ProviderContainer(
      overrides: [
        mapApiProvider.overrideWithValue(_NullMapApi()),
        networkHealthProbeProvider.overrideWithValue(
          () async => (statusCode: 200, rttMs: 1.0, dbKind: null),
        ),
        locationProvider.overrideWith((ref) => Stream.value(_pos(51.5, -0.15))),
        postsPagedApiProvider.overrideWithValue(_EmptyPagedPostsApi()),
        if (snippetsApi != null)
          clusterSnippetsApiProvider.overrideWithValue(snippetsApi),
        if (thumbnailApi != null)
          clusterThumbnailApiProvider.overrideWithValue(thumbnailApi),
        if (selection != null)
          clusterPreviewSelectionProvider.overrideWith(selection),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  Future<void> pumpMapScreen(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: MapScreen(cacheDirResolver: () async => 'test-cache-dir'),
        ),
      ),
    );
    await tester.pump();
    await attachMapPatinaEngine(tester);
  }

  testWidgets(
    'a panel push whose choreography moves focus in the same frame rebuilds '
    'no provider twice',
    (tester) async {
      final container = buildContainer();
      await pumpMapScreen(tester, container);

      // Both writes land before a single refresh pass: the push dirties
      // mapDirector through panelStack, and the focus write dirties it again
      // through mapFocus — the same-frame multi-write the sheet host's own
      // push choreography makes on device.
      container.read(panelStackProvider.notifier).push(_drillEntry);
      container
          .read(mapFocusProvider.notifier)
          .centreOnPosition(51.502, -0.152, extentMetres: 120);
      await tester.pump();
      expect(tester.takeException(), isNull);

      // The reframe the geometry publish asks for, and the drill's own two
      // camera moves, all resolve over the following frames.
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);

      container.read(panelStackProvider.notifier).pop();
      container.read(mapFocusProvider.notifier).clear();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a media-cache fetch completion landing with a selection-driven host '
    'rebuild rebuilds no provider twice',
    (tester) async {
      final snippets = _GatedSnippetsApi();
      final selection = _ScriptedSelectionNotifier();
      final container = buildContainer(
        snippetsApi: snippets,
        thumbnailApi: _PngThumbnailApi(pngBytes),
        selection: () => selection,
      );
      await pumpMapScreen(tester, container);

      // A drill scope keeps the focal coordinator live, so the cache's
      // sticky-leader input is a real dependency rather than a constant.
      container.read(panelStackProvider.notifier).push(_drillEntry);
      await tester.pump();

      selection.set([_cluster('s1')]);
      await tester.pump();
      expect(
        snippets.rounds,
        isNotEmpty,
        reason: 'the selection change must have kicked a snippet round',
      );

      // The commit and the selection change reach the same refresh pass: the
      // completion resumes on a microtask before this pump's frame, while the
      // wider selection dirties the cache (and the scene the engine host
      // listens to) for the very same pass.
      selection.set([_cluster('s1'), _cluster('s2', lat: 51.5004)]);
      snippets.rounds.first.complete([_photoPost('s1'), _photoPost('s2')]);
      await tester.pump();
      expect(tester.takeException(), isNull);

      // The thumbnail fetches the commit started land next, then the decode's
      // once-per-frame publish flush.
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
    },
  );
}
