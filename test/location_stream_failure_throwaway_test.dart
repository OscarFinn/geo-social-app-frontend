import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geolocator/geolocator.dart';

// Throwaway diagnostic: characterises how the app currently reacts to a
// CoreLocation kCLErrorDenied arriving mid-stream. Delete once the handling
// is decided — these assert today's behaviour, not the wanted behaviour.

Position _pos(double lat, double lng) => Position(
  latitude: lat,
  longitude: lng,
  timestamp: DateTime.utc(2026, 1, 1),
  accuracy: 5,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

/// Shaped like what geolocator_apple forwards for kCLErrorDomain code 1: the
/// native handler maps every non-`locationUnknown` failure onto this code.
PlatformException _denied() => PlatformException(
  code: 'LOCATION_UPDATE_FAILURE',
  message: 'The operation couldn’t be completed. (kCLErrorDomain error 1.)',
);

/// Lets pending microtasks and same-tick timers run.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'a stream failure leaves the last fix readable through .value',
    () async {
      final gps = StreamController<Position>.broadcast();
      final container = ProviderContainer(
        overrides: [locationProvider.overrideWith((ref) => gps.stream)],
      );
      addTearDown(container.dispose);
      addTearDown(gps.close);
      container.listen(locationProvider, (_, _) {}, fireImmediately: true);

      gps.add(_pos(51.5074, -0.1278));
      await _settle();
      expect(container.read(locationProvider).value?.latitude, 51.5074);

      gps.addError(_denied());
      await _settle();

      final state = container.read(locationProvider);
      expect(
        state.value?.latitude,
        51.5074,
        reason: 'every consumer reads .value, so a dead feed still looks alive',
      );
      expect(state.hasValue, isTrue);
    },
  );

  test('the retry budget is finite, and nothing re-subscribes after it', () {
    fakeAsync((async) {
      var builds = 0;
      final container = ProviderContainer(
        overrides: [
          locationProvider.overrideWith((ref) {
            builds++;
            return Stream<Position>.error(_denied());
          }),
        ],
      );
      addTearDown(container.dispose);
      container.listen(locationProvider, (_, _) {}, fireImmediately: true);
      async.flushMicrotasks();

      async.elapse(const Duration(minutes: 2));
      final afterBudget = builds;

      async.elapse(const Duration(minutes: 30));
      expect(
        builds,
        afterBudget,
        reason: 'no attempt is ever made again once the budget is spent',
      );
      expect(builds, 11, reason: 'initial build plus the default 10 retries');
      expect(container.read(locationProvider).hasError, isTrue);
    });
  });

  test('the budget spans a known wall-clock window', () {
    fakeAsync((async) {
      final attemptAt = <Duration>[];
      final container = ProviderContainer(
        overrides: [
          locationProvider.overrideWith((ref) {
            attemptAt.add(async.elapsed);
            return Stream<Position>.error(_denied());
          }),
        ],
      );
      addTearDown(container.dispose);
      container.listen(locationProvider, (_, _) {}, fireImmediately: true);
      async.elapse(const Duration(minutes: 2));

      expect(attemptAt.first, Duration.zero);
      expect(
        attemptAt.last,
        const Duration(milliseconds: 38200),
        reason: 'a feed still failing 38s after the first error never recovers',
      );
    });
  });

  test(
    'a failure inside the budget heals when a retry re-subscribes',
    () async {
      final gps = StreamController<Position>.broadcast();
      final container = ProviderContainer(
        overrides: [locationProvider.overrideWith((ref) => gps.stream)],
      );
      addTearDown(container.dispose);
      addTearDown(gps.close);
      container.listen(locationProvider, (_, _) {}, fireImmediately: true);

      gps.add(_pos(51.5074, -0.1278));
      await _settle();
      gps.addError(_denied());
      await _settle();

      // First retry lands at 200ms; after it re-subscribes, fresh fixes flow.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      gps.add(_pos(51.6000, -0.1278));
      await _settle();

      expect(container.read(locationProvider).value?.latitude, 51.6000);
      expect(container.read(locationProvider).hasError, isFalse);
    },
  );
}
