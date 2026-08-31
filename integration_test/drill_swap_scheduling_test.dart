/// Device-only scheduling probe for the drill: swaps drill roots and levels
/// faster than the camera can settle. That overlap is the only condition
/// under which an in-pass listener cascade reaches the live engine and gets a
/// pose answer back inside its own stack frame, which is what turns a
/// listener write into a second flush of a provider the refresh pass has
/// already built. A widget test cannot stand in — its fake bindings record a
/// camera write and hand back a canned pose on request, never driving the
/// pose listener from inside the write, so the re-entrant path is unreachable
/// there.
///
/// Any `Tried to rebuild ... multiple times in the same frame` fails the run
/// (see [FaultProbe] for why only the first is diagnostic).
///
/// Drive with:
///   `flutter test integration_test/drill_swap_scheduling_test.dart -d <id>`
library;

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';

import './scheduling_probe.dart';

/// The browse zoom each round starts from: high enough that a rank spread of
/// drillable clusters exists, low enough that the spread's members are far
/// apart, so a swap between them is a camera jump big enough to outrun the
/// viewport cull's pad.
const _kBrowseZoom = 17.0;

/// Times the whole swap set is repeated within one round.
const _kBurstPasses = 3;

/// Quiet time after a burst, so an in-flight cascade has frames to land in
/// before the round is unwound.
const _kBurstTail = Duration(milliseconds: 900);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The engine texture mounts via the app's own setState after the engine
  // handshake; the default frame policy renders only pumped frames, so
  // app-scheduled ones must be honoured or the map never appears.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('rapid drill swaps never rebuild a provider twice in a frame', (
    tester,
  ) async {
    await dotenv.load(fileName: '.env');

    final probe = FaultProbe('REPRO');
    probe.installErrorHook();

    final (:container, :hooks) = await bootMapScreen(tester, probe: probe);

    await settleToBrowsePose(tester, hooks, container, zoom: _kBrowseZoom);

    for (var round = 0; round < kProbeCadences.length; round++) {
      if (round > 0) {
        await settleToBrowsePose(tester, hooks, container, zoom: _kBrowseZoom);
      }
      final cadence = kProbeCadences[round];
      final spread = hooks.rankSpreadSeedIds();
      probe.log(
        'round $round cadence=${cadence.inMilliseconds}ms '
        'spread=${spread.length} clusters=${container.read(clustersProvider).length}',
      );
      expect(
        spread.length,
        greaterThanOrEqualTo(2),
        reason:
            'the dataset served fewer than two drillable clusters at '
            'z$_kBrowseZoom, so the swap recipe cannot be driven',
      );

      await tester.runAsync(() async {
        // One settled drill-in opens the level and captures the ghost set
        // every transfer below retargets.
        await hooks.drillIntoCluster(spread.first);
        await hooks.settleToMedium();
        await Future<void>.delayed(const Duration(milliseconds: 300));

        for (var pass = 0; pass < _kBurstPasses; pass++) {
          // Ghost transfers: successive ClusterEntry replacements at the same
          // stack depth, each moving the focal point far enough to reframe.
          for (final seed in spread.skip(1)) {
            probe.fire(() => hooks.transferToGhost(seed));
            await Future<void>.delayed(cadence);
          }
          // Sub-cluster drills: stack pushes, which swing the sheet back to
          // its opening detent and so swing the engine's insets with it.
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

      // Unwind to bare map. Bounded rather than "while not empty": a declined
      // pop would otherwise spin here forever.
      await tester.runAsync(() async {
        for (var i = 0; i < 12; i++) {
          if (container.read(panelStackProvider).isEmpty) break;
          container.read(panelStackProvider.notifier).pop();
          await Future<void>.delayed(const Duration(milliseconds: 90));
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await tester.pump();

      probe.log('round $round done, faults=${probe.faults.length}');
    }

    probe.failIfFaulted('rapid drill swaps');
  });
}
