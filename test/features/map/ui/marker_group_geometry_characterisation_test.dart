/// Pins `MarkerGroup`'s solved connector geometry — the maths inside
/// `publish()` that `docs/marker-organisation-plan.md` extracts into an
/// engine-side frame solver (`core/engines/map_render/frame_solver.dart`) —
/// so the extraction cannot silently shift a single pixel. Captured once
/// and asserted verbatim; must read identically regardless of which side of
/// the extraction `publish()` calls into.
library;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/patina_vector_overlay_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';

import '../../../support/fake_maplibre_platform.dart';
import '../../../support/fake_patina_vector_notifier.dart';

/// Mirrors `connector_publish_triggers_test.dart`'s own null map API — these
/// tests never touch fetched near/far content, only the connector geometry
/// `previewSelectionProvider` drives.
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

class FakePreviewSelectionNotifier extends PreviewSelectionNotifier {
  FakePreviewSelectionNotifier([PreviewSlotAssignment? initial])
    : _initial = initial ?? (selected: const [], slots: const {});

  final PreviewSlotAssignment _initial;

  @override
  PreviewSlotAssignment build() => _initial;

  void publish(PreviewSlotAssignment next) => state = next;
}

/// The camera target every pose below is centred on, so the two markers'
/// fixed offsets from it are the only thing that changes screen position
/// between poses.
const _targetLat = 51.5074;
const _targetLng = -0.1278;

MarkerCluster _cluster(
  String id, {
  required double lat,
  required double lng,
  required double centroidLat,
  required double centroidLng,
  required PostType postType,
}) => MarkerCluster(
  seed: NearPoint(
    id: id,
    lat: lat,
    lng: lng,
    score: 0,
    publishedAt: DateTime.utc(2026, 1, 1),
    visibility: Visibility.public,
    isFriend: false,
    isOwn: false,
    postType: postType,
  ),
  count: 1,
  radiusMetres: 100,
  spread: 0,
  memberIds: [id],
  hull: const [],
  centroid: (lat: centroidLat, lng: centroidLng),
);

/// A text-only marker and a photo marker, each with its centroid offset
/// from its own ground seed so every pose draws a real connector rather
/// than the "card sits on its own ground point" empty case.
List<MarkerCluster> _markers() => [
  _cluster(
    'text-a',
    lat: _targetLat - 0.0015,
    lng: _targetLng - 0.0008,
    centroidLat: _targetLat + 0.0004,
    centroidLng: _targetLng - 0.0002,
    postType: PostType.textOnly,
  ),
  _cluster(
    'photo-b',
    lat: _targetLat + 0.0012,
    lng: _targetLng + 0.0018,
    centroidLat: _targetLat - 0.0003,
    centroidLng: _targetLng + 0.0006,
    postType: PostType.camera,
  ),
];

Future<ProviderContainer> _pumpMapScreen(
  WidgetTester tester, {
  required FakeMapLibrePlatform platform,
  required FakePreviewSelectionNotifier previewNotifier,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final previousFactory = MapLibrePlatform.createInstance;
  addTearDown(() => MapLibrePlatform.createInstance = previousFactory);
  MapLibrePlatform.createInstance = () => platform;
  platform.triggerPlatformViewCreated = true;

  final container = ProviderContainer(
    overrides: [
      mapApiProvider.overrideWithValue(_NullMapApi()),
      healthProbeProvider.overrideWithValue(
        () async => (statusCode: 200, rttMs: 1.0),
      ),
      getCurrentPositionProvider.overrideWithValue(
        () async => _pos(_targetLat, _targetLng),
      ),
      locationProvider.overrideWith((ref) => const Stream<Position>.empty()),
      patinaVectorOverlayProvider.overrideWith(
        () => FakePatinaVectorNotifier(),
      ),
      previewSelectionProvider.overrideWith(() => previewNotifier),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: MapScreen()),
    ),
  );
  await tester.pumpAndSettle();

  return container;
}

Future<void> _triggerStyleLoaded(
  WidgetTester tester,
  FakeMapLibrePlatform platform,
) async {
  await tester.runAsync(() async {
    platform.onMapStyleLoadedPlatform.call(null);
    for (var i = 0; i < 600; i++) {
      final layered = platform
          .callsFor('addSymbolLayer')
          .any((c) => c.positionalArgs[1] == kCardLayer);
      if (layered) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  await tester.pumpAndSettle();
}

/// Drives the fake platform's camera to [pose] and waits for the settle —
/// mirrors a real gesture ending, which is what fires `_onCameraIdle` and,
/// through it, `MarkerGroup.publish`.
Future<void> _settleCamera(
  WidgetTester tester,
  FakeMapLibrePlatform platform,
  CameraPosition pose,
) async {
  platform.onCameraMovePlatform.call(pose);
  await tester.pump();
  platform.onCameraIdlePlatform.call(pose);
  await tester.pumpAndSettle();
}

Map<String, dynamic>? _lastConnectorWrite(FakeMapLibrePlatform platform) {
  final writes = platform
      .callsFor('setGeoJsonSource')
      .where((c) => c.positionalArgs[0] == kConnectorSource)
      .toList();
  if (writes.isEmpty) return null;
  return writes.last.positionalArgs[1] as Map<String, dynamic>;
}

/// One feature's geometry coordinates and every property but `seedId`'s own
/// piece ordinal (`-0`, `-1`, ... on the id) — the ordinal is an artefact of
/// list position, not solved geometry, and this test cares about the solve.
Map<String, dynamic> _stableFeature(Map<String, dynamic> feature) => {
  'coordinates': feature['geometry']['coordinates'],
  'properties': feature['properties'],
};

List<Map<String, dynamic>> _stableFeatures(Map<String, dynamic> fc) =>
    (fc['features'] as List)
        .cast<Map<String, dynamic>>()
        .map(_stableFeature)
        .toList();

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group(
    'marker group geometry through the real screen',
    skip:
        'patina migration phase 4 (markers) revives this — drives the '
        'connector layer through a real MapScreen + FakeMapLibrePlatform, '
        'which never attaches with MapLibreMap unmounted (see '
        'map_screen.dart\'s patina-migration comments)',
    () {
      /// Three camera poses spanning bearing, both pitch states the plan calls
      /// out (0 and 60), and two zooms — against the fixed two-marker selection,
      /// this is the current code's whole solved-geometry surface for the move.
      testWidgets(
        'connector geometry solved per pose is pinned against the current code',
        (tester) async {
          final platform = FakeMapLibrePlatform();
          final previewNotifier = FakePreviewSelectionNotifier();
          await _pumpMapScreen(
            tester,
            platform: platform,
            previewNotifier: previewNotifier,
          );
          await _triggerStyleLoaded(tester, platform);

          final markers = _markers();
          previewNotifier.publish((
            selected: markers,
            slots: {for (final m in markers) m.seed.id: 0},
          ));
          await tester.pumpAndSettle();

          const poses = [
            CameraPosition(
              target: LatLng(_targetLat, _targetLng),
              zoom: 15,
              bearing: 0,
              tilt: 0,
            ),
            CameraPosition(
              target: LatLng(_targetLat, _targetLng),
              zoom: 16,
              bearing: 90,
              tilt: 60,
            ),
            CameraPosition(
              target: LatLng(_targetLat, _targetLng),
              zoom: 17,
              bearing: 225,
              tilt: 45,
            ),
          ];

          final capturedByPose = <List<Map<String, dynamic>>>[];
          for (final pose in poses) {
            platform.reset();
            await _settleCamera(tester, platform, pose);
            final fc = _lastConnectorWrite(platform);
            expect(
              fc,
              isNotNull,
              reason: 'pose $pose produced no connector write',
            );
            capturedByPose.add(_stableFeatures(fc!));
          }

          // Pinned verbatim against the baselines below (see the file header).
          expect(capturedByPose[0], _kPoseFlatFeatures);
          expect(capturedByPose[1], _kPoseTiltedBearing90Features);
          expect(capturedByPose[2], _kPoseTiltedBearing225Features);
        },
      );
    },
  );
}

// ── Captured baselines ──────────────────────────────────────────────────
//
// Empirically recorded, never hand-derived: regenerate only by rerunning
// this test against code you trust and copying its actual output back in.

const _kPoseFlatFeatures = <Map<String, dynamic>>[
  {
    'coordinates': [-0.128, 51.507799999999996],
    'properties': {
      'seedId': 'text-a',
      'piece': 'pointer',
      'iconImage': 'connector-triangle',
      'iconOffset': [-27.962026667781174, 4.0],
      'iconScale': 1.0,
      'iconRotate': 0.0,
      'sortKey': 392.04976383782923,
    },
  },
  {
    'coordinates': [-0.12860000000000582, 51.5070753115787],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-run-176',
      'iconScale': 1.0,
      'iconRotate': 0.0,
      'sortKey': 392.04976383782923,
    },
  },
  {
    'coordinates': [-0.1272, 51.507099999999994],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'pointer',
      'iconImage': 'connector-triangle',
      'iconOffset': [68.0, 44.0],
      'iconScale': 1.0,
      'iconRotate': 270.0,
      'sortKey': 444.46250457316637,
    },
  },
  {
    'coordinates': [-0.12623440475462644, 51.50843554300689],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'run',
      'iconImage': 'connector-run-10',
      'iconScale': 1.0,
      'iconRotate': 90.0,
      'sortKey': 444.46250457316637,
    },
  },
  {
    'coordinates': [-0.12600000000000477, 51.50843554300689],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'run',
      'iconImage': 'connector-corner-6',
      'iconScale': 1.0,
      'iconRotate': 180.0,
      'sortKey': 444.46250457316637,
    },
  },
  {
    'coordinates': [-0.12600000000000477, 51.50854657919181],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'run',
      'iconImage': 'connector-run-8',
      'iconScale': 1.0,
      'iconRotate': 0.0,
      'sortKey': 444.46250457316637,
    },
  },
];

const _kPoseTiltedBearing90Features = <Map<String, dynamic>>[
  {
    'coordinates': [-0.128, 51.507799999999996],
    'properties': {
      'seedId': 'text-a',
      'piece': 'pointer',
      'iconImage': 'connector-triangle',
      'iconOffset': [11.963777546171286, 91.60155300788395],
      'iconScale': 1.0,
      'iconRotate': 270.0,
      'sortKey': 431.44106693370685,
    },
  },
  {
    'coordinates': [-0.12739085539010375, 51.50686387424063],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-run-100',
      'iconScale': 1.0128754702414893,
      'iconRotate': 90.0,
      'sortKey': 431.44106693370685,
    },
  },
  {
    'coordinates': [-0.12739085539010375, 51.506492313795356],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-corner-6',
      'iconScale': 1.0128754702414893,
      'iconRotate': 90.0,
      'sortKey': 431.44106693370685,
    },
  },
  {
    'coordinates': [-0.12802038880056443, 51.50652782119618],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-run-46',
      'iconScale': 0.9929243566348158,
      'iconRotate': 0.0,
      'sortKey': 431.44106693370685,
    },
  },
  {
    'coordinates': [-0.12860000000000582, 51.50656051282372],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-corner-6',
      'iconScale': 0.9738287694738011,
      'iconRotate': 270.0,
      'sortKey': 431.44106693370685,
    },
  },
  {
    'coordinates': [-0.12860000000000582, 51.506216867143046],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-run-100',
      'iconScale': 0.9738287694738011,
      'iconRotate': 90.0,
      'sortKey': 431.44106693370685,
    },
  },
  {
    'coordinates': [-0.1272, 51.507099999999994],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'pointer',
      'iconImage': 'connector-triangle',
      'iconOffset': [-33.78206481449922, 42.86533389318768],
      'iconScale': 1.0,
      'iconRotate': 90.0,
      'sortKey': 395.06826434313825,
    },
  },
  {
    'coordinates': [-0.12600000000000477, 51.50798214675465],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'run',
      'iconImage': 'connector-run-166',
      'iconScale': 1.054269311069234,
      'iconRotate': 90.0,
      'sortKey': 395.06826434313825,
    },
  },
];

const _kPoseTiltedBearing225Features = <Map<String, dynamic>>[
  {
    'coordinates': [-0.128, 51.507799999999996],
    'properties': {
      'seedId': 'text-a',
      'piece': 'pointer',
      'iconImage': 'connector-triangle',
      'iconOffset': [76.59746627134967, 60.41822638994478],
      'iconScale': 1.0,
      'iconRotate': 180.0,
      'sortKey': 464.6490601913856,
    },
  },
  {
    'coordinates': [-0.12844523104561745, 51.50718154692103],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-run-98',
      'iconScale': 1.035374654147399,
      'iconRotate': 0.0,
      'sortKey': 464.6490601913856,
    },
  },
  {
    'coordinates': [-0.12879680335817056, 51.50697138056933],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-corner-6',
      'iconScale': 1.0584191034518826,
      'iconRotate': 90.0,
      'sortKey': 464.6490601913856,
    },
  },
  {
    'coordinates': [-0.12835335710866502, 51.50669537018065],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-run-196',
      'iconScale': 1.0584191034518826,
      'iconRotate': 90.0,
      'sortKey': 464.6490601913856,
    },
  },
  {
    'coordinates': [-0.12791083133311076, 51.50641993104781],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-corner-6',
      'iconScale': 1.0584191034518826,
      'iconRotate': 270.0,
      'sortKey': 464.6490601913856,
    },
  },
  {
    'coordinates': [-0.12825333138829365, 51.506161538712135],
    'properties': {
      'seedId': 'text-a',
      'piece': 'run',
      'iconImage': 'connector-run-98',
      'iconScale': 1.0825127097235425,
      'iconRotate': 0.0,
      'sortKey': 464.6490601913856,
    },
  },
  {
    'coordinates': [-0.1272, 51.507099999999994],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'pointer',
      'iconImage': 'connector-triangle',
      'iconOffset': [27.854377487115627, 4.0],
      'iconScale': 1.0,
      'iconRotate': 0.0,
      'sortKey': 433.09544170202645,
    },
  },
  {
    'coordinates': [-0.12686756198951343, 51.50748685597305],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'run',
      'iconImage': 'connector-run-240',
      'iconScale': 0.9589174254305001,
      'iconRotate': 0.0,
      'sortKey': 433.09544170202645,
    },
  },
  {
    'coordinates': [-0.12637834979847185, 51.50783255344326],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'run',
      'iconImage': 'connector-corner-6',
      'iconScale': 0.9155003372118388,
      'iconRotate': 270.0,
      'sortKey': 433.09544170202645,
    },
  },
  {
    'coordinates': [-0.1265992956205082, 51.50797007160456],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'run',
      'iconImage': 'connector-run-126',
      'iconScale': 0.9155003372118388,
      'iconRotate': 90.0,
      'sortKey': 433.09544170202645,
    },
  },
  {
    'coordinates': [-0.1268161597624271, 51.50810504889713],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'run',
      'iconImage': 'connector-corner-6',
      'iconScale': 0.9155003372118388,
      'iconRotate': 90.0,
      'sortKey': 433.09544170202645,
    },
  },
  {
    'coordinates': [-0.12636860948947515, 51.50837646149894],
    'properties': {
      'seedId': 'photo-b',
      'piece': 'run',
      'iconImage': 'connector-run-240',
      'iconScale': 0.8758445552711069,
      'iconRotate': 0.0,
      'sortKey': 433.09544170202645,
    },
  },
];
