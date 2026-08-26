import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'package:geo_social/core/observability/camera_log.dart';
import 'package:geo_social/core/observability/drill_log_file.dart';
import 'package:geo_social/core/observability/drill_profile.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import 'package:geo_social/core/observability/fault_observer.dart';
import 'package:geo_social/core/observability/fault_sink.dart';
import 'package:geo_social/core/observability/instrumentation.dart';
import 'package:geo_social/core/observability/map_log_file.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';
import 'package:geo_social/features/posts/post_stats_api.dart';
import 'package:geo_social/app/router.dart';

/// Name of the on-device fault log file, under the app's documents
/// directory (see [_faultLogFile]).
const _kFaultLogFileName = 'faults.log';

Future<File> _faultLogFile() async {
  final dir = await getApplicationDocumentsDirectory();
  return File('${dir.path}/$_kFaultLogFileName');
}

/// Directory for the on-device profile files (settle and drill).
/// `getExternalStorageDirectory` is adb-pullable with no `run-as` on
/// Android; other platforms have no matching public-storage concept, so they
/// fall back to the same documents directory the fault log uses.
Future<Directory> _profileLogDirectory() async {
  if (Platform.isAndroid) {
    final dir = await getExternalStorageDirectory();
    if (dir != null) return dir;
  }
  return getApplicationDocumentsDirectory();
}

/// `<prefix>-<yyyyMMdd-HHmmss>.jsonl`, stamped once so every record in this
/// run lands in the same file.
String _profileLogFileName(String prefix, DateTime now) {
  String two(int n) => n.toString().padLeft(2, '0');
  final date = '${now.year}${two(now.month)}${two(now.day)}';
  final time = '${two(now.hour)}${two(now.minute)}${two(now.second)}';
  return '$prefix-$date-$time.jsonl';
}

/// Prints the previous run's fault file, if any, then truncates it so this
/// run starts a fresh section. This is the boot-crash triage step: a Dart
/// crash leaves its stack in the file; a native crash leaves nothing, which
/// is itself the answer (go to the Xcode/adb device log instead). Every step
/// is guarded so a failure here can never itself crash the app it exists to
/// diagnose.
Future<void> _triagePreviousRun(File file) async {
  try {
    if (await file.exists()) {
      final previous = await file.readAsString();
      if (previous.isNotEmpty) {
        debugPrint('[FAULT] previous run:\n$previous');
      }
      await file.writeAsString('');
    }
  } catch (error) {
    debugPrint('[FAULT] failed to read back previous run: $error');
  }
}

void main() {
  // FlutterError/PlatformDispatcher handlers and runApp itself all need to
  // be inside the guarded zone — dotenv.load() is a crash suspect too, so it
  // moves inside here rather than running before any handler is installed.
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      FlutterError.onError = (details) {
        faultLog.report(
          details.exception,
          details.stack,
          context: 'FlutterError',
          fatal: true,
        );
        FlutterError.presentError(details);
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        faultLog.report(
          error,
          stack,
          context: 'PlatformDispatcher',
          fatal: true,
        );
        return true;
      };

      final file = await _faultLogFile();
      await _triagePreviousRun(file);
      faultLog.addSink(ConsoleFaultSink());
      faultLog.addSink(FileFaultSink(file));

      // Compile-time gated so a release build tree-shakes the whole path,
      // path_provider call included.
      if (kMapLog) {
        final dir = await _profileLogDirectory();
        final mapFile = File(
          '${dir.path}/${_profileLogFileName('map', DateTime.now())}',
        );
        final mapLog = MapLogFile(mapFile);
        settleProfiler.onSettleClosed = mapLog.receiveSettle;
        cameraLog.onEvent = mapLog.receiveCamera;
        cameraLog.onEngineEvent = mapLog.receiveEngine;
        debugPrint('${MapLogFile.logPrefix} file=${mapFile.path}');
      }

      if (kDrillProfiling) {
        final dir = await _profileLogDirectory();
        final drillFile = File(
          '${dir.path}/${_profileLogFileName('drill', DateTime.now())}',
        );
        drillProfiler.onTripClosed = DrillLogFile(drillFile).receive;
        debugPrint('${DrillProfiler.logPrefix} file=${drillFile.path}');
      }

      await dotenv.load();
      profilingObserver.startTimer();
      // Portrait-only for now: the panels' detent sizing is derived for a
      // portrait viewport and breaks on landscape (see features/map context).
      // Landscape is a separate design pass, not a config flip.
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
      runApp(
        ProviderScope(
          observers: [profilingObserver, FaultObserver()],
          overrides: [
            postStatsApiProvider.overrideWithValue(HttpPostStatsApi()),
          ],
          child: const GeoSocialApp(),
        ),
      );
    },
    (error, stack) =>
        faultLog.report(error, stack, context: 'runZonedGuarded', fatal: true),
  );
}

class GeoSocialApp extends ConsumerWidget {
  const GeoSocialApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    return MaterialApp.router(title: 'Geo Social', routerConfig: router);
  }
}
