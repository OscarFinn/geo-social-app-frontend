/// Device-only reload probe. Two questions on one drive, both answered by
/// [reloadProbe]'s counters:
///
/// During churn — does a card stay glued to a screen position while the
/// camera moves under it? A live card is placed by the engine's own
/// projections and a fading one by the overlay's Dart reprojection of the
/// ground it left from, so either can only pin if something upstream stopped
/// feeding it. The stuck-card detector counts cards holding one rect across
/// frames the pose moved through, and the rejoin split says how much of the
/// leave/join traffic is one set of markers flapping rather than real level
/// changes.
///
/// After churn — does a map nobody is touching stop rebuilding its marker
/// content at all? That is the hold, and it is the only part asserted on.
///
/// The churn recipe is `drill_swap_scheduling_test.dart`'s, round for round,
/// because that is the drive the symptom was watched in. Its own drive rather
/// than a second case there: two [MapPatina] mounts in one file overlap, and
/// the second boot's engine attach lands after the first case has completed,
/// which fails that case on a `MissingPluginException` whatever it measured.
///
/// Read-only by construction: nothing here publishes, saves or deletes, so a
/// run leaves no post and no draft behind.
///
/// Drive with:
///   `flutter test integration_test/static_hold_reload_test.dart -d <id>`
library;

import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import 'package:geo_social/core/observability/reload_probe.dart';
import 'package:geo_social/features/map/clusters_provider.dart';

import './scheduling_probe.dart';

/// The browse zoom each round starts from — the drill probe's own, so the
/// churn works the same cluster spread it does.
const _kBrowseZoom = 17.0;

/// Times the whole swap set is repeated within one round — the drill probe's
/// own count.
const _kBurstPasses = 3;

/// Quiet time after a burst, so an in-flight cascade has frames to land in
/// before the round is unwound.
const _kBurstTail = Duration(milliseconds: 900);

/// Time given to in-flight fetches, decodes and settles before a hold's
/// window opens, so a decode the churn started can't be charged to the hold.
const _kQuiesce = Duration(milliseconds: 1500);

/// One hold: [_kHoldSlices] slices of [_kHoldSlice] real time, pumped between
/// slices and driven by nothing at all in between.
const _kHoldSlices = 6;
const _kHoldSlice = Duration(seconds: 1);

/// Name of the on-device trail file this run writes -- fixed rather than
/// timestamped, so a repeat run and its `adb pull` never have to chase a new
/// name.
const _kTrailFileName = 'reload-trail.log';

/// Where [_kTrailFileName] lives: external storage on Android, which `adb
/// pull` reaches with no `run-as` on a debug build (mirrors `main.dart`'s
/// `_profileLogDirectory`); the app's own documents dir elsewhere, since
/// neither iOS nor a desktop target has that concept.
Future<File> _trailFile() async {
  Directory? dir;
  if (Platform.isAndroid) dir = await getExternalStorageDirectory();
  dir ??= await getApplicationDocumentsDirectory();
  return File('${dir.path}/$_kTrailFileName');
}

/// Appends [window]'s trail lines to [file] the instant that window closes,
/// so a run killed partway through still leaves every earlier window on
/// disk -- what a debugPrint dump at test end can't promise once the
/// trail's own volume outruns debugPrint's own throttling. One
/// open-write-close per call (the same shape `FileFaultSink`/`MapLogFile`
/// use), so nothing is left buffered in Dart across calls to lose on exit.
void _appendTrail(File file, String window, List<String> lines) {
  final buffer = StringBuffer('== window=$window ==\n');
  for (final line in lines) {
    buffer.writeln(line);
  }
  file.writeAsStringSync(buffer.toString(), mode: FileMode.append);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The engine texture mounts via the app's own setState after the engine
  // handshake; the default frame policy renders only pumped frames, so
  // app-scheduled ones must be honoured or the map never appears.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('markers track the ground through churn and settle after it', (
    tester,
  ) async {
    await dotenv.load(fileName: '.env');

    final probe = FaultProbe('HOLD');
    probe.installErrorHook();

    final (:container, :hooks) = await bootMapScreen(tester, probe: probe);

    final trailFile = await _trailFile();
    trailFile.parent.createSync(recursive: true);
    if (trailFile.existsSync()) trailFile.deleteSync();
    probe.log('reload trail file=${trailFile.path}');

    final readings = <String, ReloadCounts>{};
    ReloadCounts? drillHold;
    ReloadCounts? bareHold;

    for (var round = 0; round < kProbeCadences.length; round++) {
      final last = round == kProbeCadences.length - 1;
      await settleToBrowsePose(tester, hooks, container, zoom: _kBrowseZoom);

      final cadence = kProbeCadences[round];
      final spread = hooks.rankSpreadSeedIds();
      expect(
        spread.length,
        greaterThanOrEqualTo(2),
        reason:
            'the dataset served fewer than two drillable clusters at '
            'z$_kBrowseZoom, so the churn recipe cannot be driven',
      );

      final churnKey = 'churn-r$round-${cadence.inMilliseconds}ms';
      reloadProbe.beginWindow(churnKey);
      await tester.runAsync(() async {
        await hooks.drillIntoCluster(spread.first);
        await hooks.settleToMedium();
        await Future<void>.delayed(const Duration(milliseconds: 300));

        for (var pass = 0; pass < _kBurstPasses; pass++) {
          for (final seed in spread.skip(1)) {
            probe.fire(() => hooks.transferToGhost(seed));
            await Future<void>.delayed(cadence);
          }
          final subSeeds = [
            for (final c in container.read(clustersProvider).take(2))
              c.leader.id,
          ];
          for (final seed in subSeeds) {
            probe.fire(() => hooks.drillIntoCluster(seed));
            await Future<void>.delayed(cadence);
          }
          probe.fire(() => hooks.settleToMedium());
          await Future<void>.delayed(cadence);
        }
        await Future<void>.delayed(_kBurstTail);
      });
      await tester.pump();
      final churnCounts = reloadProbe.snapshot();
      readings[churnKey] = churnCounts;
      _appendTrail(
        trailFile,
        churnKey,
        reloadProbe.describeEngineEventTrail(churnCounts),
      );

      // The last round's drill is left open for the first hold: that is the
      // state the symptom was watched in. Every other round unwinds straight
      // away so the next one starts from a bare map.
      if (last) {
        drillHold = await _holdStill(tester, container, 'hold-drill-open');
        _appendTrail(
          trailFile,
          'hold-drill-open',
          reloadProbe.describeEngineEventTrail(drillHold),
        );
      }

      // Named so the unwind's own crumbs don't land under the window before
      // it — a window stays open until the next one opens, and the unwind is
      // deliberately part of neither the churn nor the hold.
      final unwindKey = 'unwind-r$round';
      reloadProbe.beginWindow(unwindKey);
      await _unwind(tester, container);
      final unwindCounts = reloadProbe.snapshot();
      readings[unwindKey] = unwindCounts;
      _appendTrail(
        trailFile,
        unwindKey,
        reloadProbe.describeEngineEventTrail(unwindCounts),
      );

      if (last) {
        bareHold = await _holdStill(tester, container, 'hold-bare-map');
        _appendTrail(
          trailFile,
          'hold-bare-map',
          reloadProbe.describeEngineEventTrail(bareHold),
        );
      }
    }

    // Confirms the file write actually landed, from inside this same
    // process rather than a host-side read after exit -- an iOS Simulator
    // run uninstalls this test's ephemeral app (and its sandboxed Documents
    // dir with it) within about a second of the test finishing, so a host
    // `cat` run after the fact can lose the race. Printed ahead of the bulk
    // dumps below, not after: debugPrint throttles under this much volume,
    // and it drops whatever is still queued when the process exits first.
    final trailLines = trailFile.readAsLinesSync();
    final trailWindows = trailLines
        .where((line) => line.startsWith('== window='))
        .length;
    probe.log(
      'reload trail verified windows=$trailWindows '
      'expectedWindows=${readings.length + 2} lines=${trailLines.length}',
    );

    for (final entry in readings.entries) {
      probe.log(reloadProbe.describe(entry.value));
      for (final line in reloadProbe.describeStuckCards(entry.value)) {
        probe.log('  ${entry.key} $line');
      }
    }
    for (final counts in [drillHold!, bareHold!]) {
      probe.log(reloadProbe.describe(counts));
      for (final line in reloadProbe.describeStuckCards(counts)) {
        probe.log('  $line');
      }
    }
    for (final crumb in faultLog.trail) {
      if (crumb.category == 'reload') probe.log('crumb ${crumb.message}');
    }

    for (final counts in [drillHold, bareHold]) {
      final detail = reloadProbe.describe(counts);
      expect(
        counts.recomposesTotal,
        0,
        reason: 'preview bitmaps were recomposed with no input: $detail',
      );
      expect(
        counts.recomposes[RecomposeCause.pointSetChurn] ?? 0,
        0,
        reason: 'point-set instance churn dropped live bitmaps: $detail',
      );
      expect(
        counts.thumbnailRefetches,
        0,
        reason: 'thumbnails already fetched were fetched again: $detail',
      );
      expect(
        counts.cardContentRegressions,
        0,
        reason: 'cards on screen dropped back to their skeletons: $detail',
      );
      // Zero, not a budget: with the media resolved and the camera untouched,
      // every input the scene reads is sitting still, so a republish carrying
      // the marker list already on screen has no honest source left.
      expect(
        counts.markerModelMintsUnchanged,
        0,
        reason: 'the scene republished an identical marker list: $detail',
      );
      expect(
        counts.sceneInputChurn,
        isEmpty,
        reason: 'a scene input handed back a fresh value for nothing: $detail',
      );
    }

    probe.failIfFaulted('the reload probe');
  });
}

/// Pops the panel stack back to a bare map. Bounded rather than "while not
/// empty": a declined pop would otherwise spin here forever.
Future<void> _unwind(WidgetTester tester, ProviderContainer container) async {
  await tester.runAsync(() async {
    for (var i = 0; i < 12; i++) {
      if (container.read(panelStackProvider).isEmpty) break;
      container.read(panelStackProvider.notifier).pop();
      await Future<void>.delayed(const Duration(milliseconds: 90));
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  });
  await tester.pump();
}

/// Lets everything the churn started finish, then measures a window of pure
/// waiting under [name]: no camera write, no drill action, no gesture — just
/// frames. Anything the counters catch inside it is work the pipeline did
/// with no input to react to.
Future<ReloadCounts> _holdStill(
  WidgetTester tester,
  ProviderContainer container,
  String name,
) async {
  await tester.runAsync(() async {
    await container.read(clustersProvider.notifier).whenSettled();
    await Future<void>.delayed(_kQuiesce);
  });
  await tester.pump();

  reloadProbe.beginWindow(name);
  for (var i = 0; i < _kHoldSlices; i++) {
    await tester.runAsync(() => Future<void>.delayed(_kHoldSlice));
    await tester.pump();
  }
  return reloadProbe.snapshot();
}
