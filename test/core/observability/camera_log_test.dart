import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/camera_log.dart';

void main() {
  group('enabled gate', () {
    test('every record call is a no-op when disabled', () {
      final log = CameraLog(enabled: false);
      final received = <Map<String, Object?>>[];
      log.onEvent = received.add;

      log.recordDrillTap(kind: 'live', leaderId: 'a', memberCount: 1);
      log.recordDrillTrigScope(
        prevSeedId: null,
        nextSeedId: 'a',
        landed: false,
      );
      log.recordDrillTrigClusters(
        clusterCount: 1,
        hasDrillScope: true,
        landed: false,
        settled: true,
      );
      log.recordDrillFit(
        stage: 'capture',
        minLng: 0,
        minLat: 0,
        maxLng: 1,
        maxLat: 1,
        cardCount: 0,
        insetTop: 0,
        insetRight: 0,
        insetBottom: 0,
        insetLeft: 0,
        settled: true,
      );
      log.recordDrillSettle(poseLat: 0, poseLng: 0, poseZoom: 0);
      log.recordCameraBusy(
        prevLat: 0,
        prevLng: 0,
        prevZoom: 0,
        prevBearing: 0,
        prevPitch: 0,
        poseLat: 0,
        poseLng: 0,
        poseZoom: 0,
        poseBearing: 0,
        posePitch: 0,
        deltaLat: 0,
        deltaLng: 0,
        deltaZoom: 0,
        deltaBearing: 0,
        deltaPitch: 0,
      );

      expect(received, isEmpty);
    });

    test('recordEngine is a no-op when disabled', () {
      final log = CameraLog(enabled: false);
      final received = <Map<String, Object?>>[];
      log.onEngineEvent = received.add;

      log.recordEngine('wake', {'source': 'touch_down'});

      expect(received, isEmpty);
    });
  });

  group('event fields', () {
    late CameraLog log;
    late List<Map<String, Object?>> received;

    setUp(() {
      log = CameraLog(enabled: true);
      received = <Map<String, Object?>>[];
      log.onEvent = received.add;
    });

    test('drill_tap carries kind, seed, member count and pose', () {
      log.recordDrillTap(
        kind: 'ghost',
        leaderId: 'seed-1',
        memberCount: 7,
        poseLat: 51.5,
        poseLng: -0.1,
        poseZoom: 14.0,
        poseBearing: 0.0,
        posePitch: 0.0,
      );

      final event = received.single;
      expect(event['event'], 'drill_tap');
      expect(event['ts'], isA<String>());
      expect(event['kind'], 'ghost');
      expect(event['leaderId'], 'seed-1');
      expect(event['memberCount'], 7);
      expect(event['poseLat'], 51.5);
      expect(event['poseLng'], -0.1);
      expect(event['poseZoom'], 14.0);
      expect(event['poseBearing'], 0.0);
      expect(event['posePitch'], 0.0);
    });

    test('drill_tap carries a null pose when none is available', () {
      log.recordDrillTap(kind: 'live', leaderId: 'seed-2', memberCount: 3);

      final event = received.single;
      expect(event['poseLat'], isNull);
      expect(event['poseZoom'], isNull);
    });

    test('drill_trig_scope carries both seed ids and the entry flag', () {
      log.recordDrillTrigScope(
        prevSeedId: 'old',
        nextSeedId: 'new',
        landed: true,
      );

      final event = received.single;
      expect(event['event'], 'drill_trig_scope');
      expect(event['prevSeedId'], 'old');
      expect(event['nextSeedId'], 'new');
      expect(event['landed'], isTrue);
    });

    test('drill_trig_clusters carries the list length and every flag', () {
      log.recordDrillTrigClusters(
        clusterCount: 12,
        hasDrillScope: true,
        landed: false,
        settled: false,
      );

      final event = received.single;
      expect(event['event'], 'drill_trig_clusters');
      expect(event['clusterCount'], 12);
      expect(event['hasDrillScope'], isTrue);
      expect(event['landed'], isFalse);
      expect(event['settled'], isFalse);
    });

    test('drill_fit carries bounds, counts and a refused fit as nulls', () {
      log.recordDrillFit(
        stage: 'capture',
        minLng: -0.2,
        minLat: 51.4,
        maxLng: -0.1,
        maxLat: 51.5,
        cardCount: 3,
        insetTop: 0,
        insetRight: 0,
        insetBottom: 320,
        insetLeft: 0,
        settled: true,
      );

      final event = received.single;
      expect(event['event'], 'drill_fit');
      expect(event['stage'], 'capture');
      expect(event['minLng'], -0.2);
      expect(event['maxLat'], 51.5);
      expect(event['cardCount'], 3);
      expect(event['liveHulls'], isNull);
      expect(event['ghostHulls'], isNull);
      expect(event['insetBottom'], 320);
      expect(event['fitLat'], isNull);
      expect(event['status'], isNull);
    });

    test(
      'drill_fit carries the solved pose and engine status when applied',
      () {
        log.recordDrillFit(
          stage: 'frame',
          minLng: -0.2,
          minLat: 51.4,
          maxLng: -0.1,
          maxLat: 51.5,
          cardCount: 3,
          liveHulls: 2,
          ghostHulls: 1,
          insetTop: 0,
          insetRight: 0,
          insetBottom: 320,
          insetLeft: 0,
          settled: false,
          fitLat: 51.45,
          fitLng: -0.15,
          fitZoom: 15.0,
          status: 0,
        );

        final event = received.single;
        expect(event['liveHulls'], 2);
        expect(event['ghostHulls'], 1);
        expect(event['fitLat'], 51.45);
        expect(event['fitZoom'], 15.0);
        expect(event['status'], 0);
      },
    );

    test('drill_settle carries the settled pose and a null delta with no '
        'requested fit', () {
      log.recordDrillSettle(poseLat: 51.5, poseLng: -0.1, poseZoom: 14.0);

      final event = received.single;
      expect(event['event'], 'drill_settle');
      expect(event['poseLat'], 51.5);
      expect(event['requestedStage'], isNull);
      expect(event['deltaLat'], isNull);
    });

    test('drill_settle carries the delta from the requested fit', () {
      log.recordDrillSettle(
        poseLat: 51.501,
        poseLng: -0.099,
        poseZoom: 14.1,
        requestedStage: 'frame',
        deltaLat: 0.001,
        deltaLng: 0.001,
        deltaZoom: 0.1,
      );

      final event = received.single;
      expect(event['requestedStage'], 'frame');
      expect(event['deltaLat'], 0.001);
      expect(event['deltaLng'], 0.001);
      expect(event['deltaZoom'], 0.1);
    });

    test('camera_busy carries the previous pose, the new pose and every '
        'field delta', () {
      log.recordCameraBusy(
        prevLat: 51.5,
        prevLng: -0.1,
        prevZoom: 14.0,
        prevBearing: 0.0,
        prevPitch: 0.0,
        poseLat: 51.501,
        poseLng: -0.099,
        poseZoom: 14.1,
        poseBearing: 5.0,
        posePitch: 10.0,
        deltaLat: 0.001,
        deltaLng: 0.001,
        deltaZoom: 0.1,
        deltaBearing: 5.0,
        deltaPitch: 10.0,
      );

      final event = received.single;
      expect(event['event'], 'camera_busy');
      expect(event['prevLat'], 51.5);
      expect(event['prevLng'], -0.1);
      expect(event['prevZoom'], 14.0);
      expect(event['prevBearing'], 0.0);
      expect(event['prevPitch'], 0.0);
      expect(event['poseLat'], 51.501);
      expect(event['poseLng'], -0.099);
      expect(event['poseZoom'], 14.1);
      expect(event['poseBearing'], 5.0);
      expect(event['posePitch'], 10.0);
      expect(event['deltaLat'], 0.001);
      expect(event['deltaLng'], 0.001);
      expect(event['deltaZoom'], 0.1);
      expect(event['deltaBearing'], 5.0);
      expect(event['deltaPitch'], 10.0);
    });
  });

  group('recordEngine', () {
    test('forwards event and fields verbatim onto onEngineEvent, not '
        'onEvent', () {
      final log = CameraLog(enabled: true);
      final engineReceived = <Map<String, Object?>>[];
      final cameraReceived = <Map<String, Object?>>[];
      log.onEngineEvent = engineReceived.add;
      log.onEvent = cameraReceived.add;

      log.recordEngine('wake', {'source': 'touch_down'});

      expect(cameraReceived, isEmpty);
      final event = engineReceived.single;
      expect(event['event'], 'wake');
      expect(event['ts'], isA<String>());
      expect(event['source'], 'touch_down');
    });

    test('is a no-op with no onEngineEvent wired', () {
      final log = CameraLog(enabled: true);
      // Must not throw.
      log.recordEngine('sleep', const {});
    });
  });
}
