/// Shared plumbing for the device-only scheduling probes: the fault capture
/// they fail on, the live map-screen boot they start from, and the browse
/// pose each round is driven out of.
///
/// Carries no test of its own — `flutter test` collects `*_test.dart` only,
/// so this file is a library both drives import.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/map/ui/map_screen/test_hooks.dart';

const londonLat = 51.5074;
const londonLng = -0.1278;

/// Ceiling on every awaited settle -- tiles, `/map` bands and reclusters all
/// land over the network here, so none of these can be tight.
const kSettleTimeout = Duration(seconds: 30);

/// Every driven camera move's ease.
const kPoseEase = Duration(milliseconds: 500);

/// Gap left between the steps of one burst. Each entry is one round; zero is
/// a same-microtask-queue burst, the longest still lands the next step well
/// inside the camera's 300ms ease. Varied because the fault needs a listener
/// cascade to coincide with a refresh pass that has already built the scene,
/// and which cadence lines those up is not predictable.
const kProbeCadences = <Duration>[
  Duration.zero,
  Duration(milliseconds: 16),
  Duration(milliseconds: 60),
  Duration(milliseconds: 140),
];

/// One captured fault: what threw, and which channel saw it.
typedef Fault = ({Object error, StackTrace? stack, String channel});

/// True for the scheduler's re-entrant-rebuild assertion, whichever provider
/// it happens to name.
bool isDoubleRebuild(Object error) =>
    error is StateError &&
    error.message.contains('multiple times in the same frame');

/// Second capture channel, for the case where the scheduler's assertion
/// reaches the test as a provider failure rather than a framework error.
base class _FaultRecorder extends ProviderObserver {
  _FaultRecorder(this.onFault);

  final void Function(Object error, StackTrace? stack, String channel) onFault;

  @override
  void providerDidFail(
    ProviderObserverContext context,
    Object error,
    StackTrace stackTrace,
  ) {
    final name = context.provider.name ?? context.provider.runtimeType;
    onFault(error, stackTrace, 'providerDidFail($name)');
  }
}

/// Collects every re-entrant-rebuild assertion a drive provokes, off both
/// channels one can reach the test by.
///
/// Only the first is diagnostic: riverpod 3.2.1's `_performRefresh` has no
/// try/finally around its debug set, so the first throw leaves that set
/// populated and every later flush trips the same assertion whatever its own
/// cause.
class FaultProbe {
  FaultProbe(this.tag);

  /// Prefix on every line this probe prints, so one drive's output is
  /// greppable out of a device log carrying the app's own.
  final String tag;

  final faults = <Fault>[];

  void log(String message) => debugPrint('[$tag] $message');

  void record(Object error, StackTrace? stack, String channel) {
    if (!isDoubleRebuild(error)) {
      log('other error via $channel: $error');
      return;
    }
    faults.add((error: error, stack: stack, channel: channel));
    if (faults.length == 1) {
      log('FIRST FAULT via $channel\n$error\n${stack ?? StackTrace.current}');
    } else {
      log('echo #${faults.length} via $channel: $error');
    }
  }

  /// The observer half of the capture, for the drive's own container.
  ProviderObserver get observer => _FaultRecorder(record);

  /// The framework half. The fault surfaces from inside a widget build
  /// (riverpod's scope runs the refresh pass there), so the framework reports
  /// it rather than throwing at the driving code. Chained rather than
  /// replaced: the original handler is what actually fails the test, and
  /// swallowing it would trip flutter_test's own "a test overrode
  /// FlutterError.onError" assert.
  void installErrorHook() {
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      record(details.exception, details.stack, 'FlutterError');
      previousOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = previousOnError);
  }

  /// Starts [action] without awaiting it: its own writes land synchronously,
  /// and the recompute and camera ease it kicks off are deliberately still in
  /// flight when the next step arrives.
  void fire(Future<void> Function() action) {
    unawaited(
      action().catchError(
        (Object error, StackTrace stack) => record(error, stack, 'fired step'),
      ),
    );
  }

  /// Fails the drive if anything was captured, quoting the first fault
  /// verbatim. [what] names the drive in the failure.
  void failIfFaulted(String what) {
    if (faults.isEmpty) return;
    final first = faults.first;
    fail(
      '$what re-entered the refresh pass '
      '(${faults.length} fault(s), first via ${first.channel}):\n'
      '${first.error}\n${first.stack}',
    );
  }
}

/// Mounts a live [MapScreen] against a fixed London fix and waits for the
/// engine and the initial banded `/map` sweep to land. [overrides] are added
/// after the location one, so a drive can replace it.
Future<({ProviderContainer container, MapScreenTestHooks hooks})> bootMapScreen(
  WidgetTester tester, {
  required FaultProbe probe,
  List<Override> overrides = const [],
}) async {
  final container = ProviderContainer(
    overrides: [
      locationProvider.overrideWith((ref) => Stream.value(londonPosition)),
      ...overrides,
    ],
    observers: [probe.observer],
  );
  addTearDown(container.dispose);

  MapScreenTestHooks? hooks;

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: MapScreen(onTestHooksReady: (h) => hooks = h)),
    ),
  );

  await tester.runAsync(() async {
    while (hooks == null) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    await hooks!.nextSettle(timeout: kSettleTimeout);
    // Drills and placements alike want a scene with real content under them,
    // so the initial banded sweep has to have fully landed first.
    await hooks!.waitForInitialMapLoad();
  });
  await tester.pump();

  return (container: container, hooks: hooks!);
}

/// Returns the camera to the browse pose a round starts from, and gives the
/// recluster at that pose time to land. The intermediate zoom guarantees a
/// move — and so a settle to await — even when the camera already sits at
/// [zoom].
Future<void> settleToBrowsePose(
  WidgetTester tester,
  MapScreenTestHooks hooks,
  ProviderContainer container, {
  required double zoom,
}) async {
  await tester.runAsync(() async {
    for (final z in [15.0, zoom]) {
      hooks.setCamera(
        lat: londonLat,
        lng: londonLng,
        zoom: z,
        pitch: 0,
        ease: kPoseEase,
      );
      await hooks.nextSettle(timeout: kSettleTimeout);
    }
    await container.read(clustersProvider.notifier).whenSettled();
    await Future<void>.delayed(const Duration(milliseconds: 400));
  });
  await tester.pump();
}

final londonPosition = Position(
  latitude: londonLat,
  longitude: londonLng,
  timestamp: DateTime.now(),
  accuracy: 5,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);
