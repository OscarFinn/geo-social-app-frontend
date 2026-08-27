/// Device-only scheduling probe for the create-post surface: opens, adjusts
/// and cancels a placement faster than the camera can settle. The surface's
/// director listener writes the engine from inside the pass that notified it
/// — an eased `setCamera` on the compose → placing transition (adjust pin),
/// and another on the close restore (cancel) — so if the live engine answers
/// an eased write with a pose inside that same stack frame, the pose
/// handlers' provider writes land in a refresh pass that has already built
/// the scene. That is the `Tried to rebuild ... multiple times in the same
/// frame` fault class the drill probe covers from the other side.
///
/// Whether this egress can actually close that loop is the open question, so
/// green is a result here, not just a pass: it is evidence the eased write
/// answers asynchronously. The per-round `in-call` counts are the direct
/// reading — a non-zero one is the engine answering a driven step with a pose
/// or a settle inside that step's own call. `reached` and the zoom span are
/// the control: they say the surface really made the transitions, since every
/// step here is a no-op from the wrong state.
///
/// Cancel-only by construction: publish and save-draft are the two actions
/// that would reach the server, and neither is driven, so a run leaves no
/// post, no draft and no upload behind.
///
/// Drive with:
///   `flutter test integration_test/compose_churn_scheduling_test.dart -d <id>`
library;

import 'dart:math' show max, min;

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/location_current_fn_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/pin_placement_surface.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';

import './scheduling_probe.dart';

/// The browse zoom each round starts from. Only has to differ from the
/// framing placement derives from its own 50 m ring, so that opening a
/// placement and restoring the camera on cancel are both real moves rather
/// than writes the surface's at-framing check skips.
const _kBrowseZoom = 16.0;

/// Create → compose → adjust → compose → cancel cycles per round.
const _kBurstCycles = 3;

/// Quiet time after a burst, so an in-flight cascade has frames to land in
/// before the round is unwound.
const _kBurstTail = Duration(milliseconds: 900);

/// One round past [kProbeCadences], at a gap longer than the map screen's own
/// 300ms camera ease. The burst cadences all land the next step mid-ease, so
/// no settle ever completes inside one — and the settle cascade (pose and
/// quad published together, cluster bin, viewport cull) is the heaviest thing
/// a transition's in-pass write could land on top of. This round is the one
/// that puts them together.
const _kSettleCrossingCadence = Duration(milliseconds: 320);

/// Every cadence one round is driven at.
const _kRoundCadences = <Duration>[...kProbeCadences, _kSettleCrossingCadence];

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The engine texture mounts via the app's own setState after the engine
  // handshake; the default frame policy renders only pumped frames, so
  // app-scheduled ones must be honoured or the map never appears.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('rapid compose churn never rebuilds a provider twice in a frame', (
    tester,
  ) async {
    await dotenv.load(fileName: '.env');

    final probe = FaultProbe('CHURN');
    probe.installErrorHook();

    final (:container, :hooks) = await bootMapScreen(
      tester,
      probe: probe,
      overrides: [
        // Placement opens against a one-shot high-accuracy fix, which on a
        // device is a real platform call. Pinned to the same fix the streamed
        // location carries, so the pin, the camera and the anchor agree.
        locationCurrentFnProvider.overrideWith(
          (ref) => () async {
            return londonPosition;
          },
        ),
      ],
    );

    // The production seams: this controller is what the create FAB's
    // onPressed, the compose form's onAdjustPin and its onDiscard are all
    // bound to (see map_screen.dart and compose_panel.dart), and the handle
    // is the same one the surface writes the camera through.
    final surface = tester.widget<PinPlacementSurface>(
      find.byType(PinPlacementSurface),
    );
    final placement = surface.controller;
    final engine = surface.engine;

    // Whether a driven step is on the stack right now, and how many live pose
    // notifications arrived while it was. A non-zero in-call count is the
    // engine answering a write inside the caller's own frame — the condition
    // an in-pass listener write needs to re-enter the refresh pass. The
    // unconditional total is the control: it says the stream is live at all,
    // so a zero in-call count reads as "answered later", not "never fired".
    var inDrivenStep = false;
    var poseTicks = 0;
    var inCallPoseTicks = 0;
    final poses = engine.poseListenable;
    if (poses == null) {
      fail('the engine mounted without a pose stream to observe');
    }
    void onPose() {
      poseTicks++;
      if (inDrivenStep) inCallPoseTicks++;
    }

    poses.addListener(onPose);
    addTearDown(() => poses.removeListener(onPose));

    // The same two readings for settles. A settle drives a far heavier
    // provider cascade than a pose tick, so one arriving inside a driven step
    // is the sharpest form of the answer-in-call the fault needs; the round
    // total says whether any landed during the burst at all.
    var settleTicks = 0;
    var inCallSettleTicks = 0;
    final settles = hooks.settledPose;
    if (settles == null) {
      fail('the engine mounted without a settle stream to observe');
    }
    void onSettle() {
      settleTicks++;
      if (inDrivenStep) inCallSettleTicks++;
    }

    settles.addListener(onSettle);
    addTearDown(() => settles.removeListener(onSettle));

    /// Runs [step] and returns how many pose notifications it answered with
    /// inside its own call.
    int measure(void Function() step) {
      final before = inCallPoseTicks;
      inDrivenStep = true;
      try {
        step();
      } finally {
        inDrivenStep = false;
      }
      return inCallPoseTicks - before;
    }

    await settleToBrowsePose(tester, hooks, container, zoom: _kBrowseZoom);

    // Control reading, before any churn: an eased write is what the placement
    // egress makes, an instant one is the contrast. Driven at the probe's own
    // ease rather than the screen's, since only eased-vs-instant is in
    // question here, not the duration.
    await tester.runAsync(() async {
      final eased = measure(
        () => engine.setCamera(
          lat: londonLat,
          lng: londonLng,
          zoom: _kBrowseZoom + 1,
          ease: kPoseEase,
        ),
      );
      await hooks.nextSettle(timeout: kSettleTimeout);
      final instant = measure(
        () => engine.setCamera(
          lat: londonLat,
          lng: londonLng,
          zoom: _kBrowseZoom,
          ease: null,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      probe.log(
        'control: in-call pose ticks eased=$eased instant=$instant '
        '(total ticks so far $poseTicks)',
      );
    });
    await tester.pump();

    /// The options bar's create-post button (`pin-create-post`), which is
    /// mounted only once the placement camera has settled — too slow to tap
    /// inside a burst, so its handler's two writes are made directly. The pin
    /// is never nudged, so its committed coordinate is the anchor itself.
    void openCompose() {
      container.read(composeProvider.notifier).commitPin(londonLat, londonLng);
      container.read(panelStackProvider.notifier).push(const CreatePostEntry());
    }

    /// One create-post cycle at [cadence], each step left in flight: the
    /// camera ease and the recompute it kicks off are deliberately still
    /// running when the next step arrives.
    ///
    /// [syncByStep] accumulates each step's in-call pose answers. [reached]
    /// counts the cycles that actually arrived in each state, and [zooms]
    /// samples the live pose after every step — together they are what says
    /// a green round churned the surface rather than skidding over an inert
    /// one, since every one of these steps is a no-op from the wrong state.
    Future<void> churnCycle(
      Duration cadence,
      Map<String, int> syncByStep,
      Map<String, int> reached,
      List<double> zooms,
    ) async {
      Future<void> step(String name, void Function() run) async {
        syncByStep[name] = (syncByStep[name] ?? 0) + measure(run);
        await Future<void>.delayed(cadence);
        final zoom = engine.pose?.zoom;
        if (zoom != null) zooms.add(zoom);
      }

      void mark(String state, bool arrived) {
        if (arrived) reached[state] = (reached[state] ?? 0) + 1;
      }

      bool composeOnTop() =>
          container.read(panelStackProvider).lastOrNull is CreatePostEntry;
      bool surfaceActive() => container.read(composeProvider).active;
      bool stackEmpty() => container.read(panelStackProvider).isEmpty;

      // The create FAB (map_screen.dart's `fab-create` onPressed). Its own
      // work is behind an await on the one-shot fix, so this step's in-call
      // count only ever covers the call up to that await.
      await step('createFab', placement.tapCreateFab);
      mark('placing', surfaceActive() && stackEmpty());
      await step('openCompose', openCompose);
      mark('composing', surfaceActive() && composeOnTop());
      // Compose form's adjust-pin (compose_panel.dart's onAdjustPin, and the
      // bare-map tap route in map_screen.dart): the compose → placing
      // transition, whose director listener re-writes the placement framing.
      await step('adjustPin', placement.adjustPin);
      mark('replacing', surfaceActive() && stackEmpty());
      await step('reopenCompose', openCompose);
      mark('recomposing', surfaceActive() && composeOnTop());
      // Compose form's discard (compose_panel.dart's onDiscard, and the
      // options bar's `pin-cancel`): ends the surface, whose director
      // listener restores the pre-placement camera.
      await step('cancel', placement.cancelCreate);
      mark('closed', !surfaceActive() && stackEmpty());
    }

    for (var round = 0; round < _kRoundCadences.length; round++) {
      if (round > 0) {
        await settleToBrowsePose(tester, hooks, container, zoom: _kBrowseZoom);
      }
      final cadence = _kRoundCadences[round];
      probe.log('round $round cadence=${cadence.inMilliseconds}ms');

      final syncByStep = <String, int>{};
      final reached = <String, int>{};
      final zooms = <double>[];
      final settlesBefore = settleTicks;
      final inCallSettlesBefore = inCallSettleTicks;
      await tester.runAsync(() async {
        for (var cycle = 0; cycle < _kBurstCycles; cycle++) {
          await churnCycle(cadence, syncByStep, reached, zooms);
        }
        await Future<void>.delayed(_kBurstTail);

        // Unwind. cancelCreate is the surface's own teardown (compose state
        // cleared, panel stack collapsed), so it covers a burst that ended
        // mid-cycle as well as one that closed cleanly.
        final active = container.read(composeProvider).active;
        if (active || container.read(panelStackProvider).isNotEmpty) {
          placement.cancelCreate();
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      });
      await tester.pump();

      expect(
        container.read(composeProvider).active,
        isFalse,
        reason: 'the round left the create-post surface open',
      );
      // The round is only evidence if the surface actually went through the
      // transitions the director listener hangs off. Loose on purpose: what
      // the tighter counts show at each cadence is in the line below, and
      // failing here would cost the remaining rounds' readings.
      expect(
        reached['composing'] ?? 0,
        greaterThanOrEqualTo(1),
        reason: 'the churn never opened compose, so the round proves nothing',
      );
      final zoomSpan = zooms.isEmpty
          ? 'none'
          : '${zooms.reduce(min).toStringAsFixed(2)}'
                '..${zooms.reduce(max).toStringAsFixed(2)}';
      probe.log(
        'round $round done, in-call pose ticks $syncByStep, reached $reached, '
        'zoom $zoomSpan, settles ${settleTicks - settlesBefore} '
        '(in-call ${inCallSettleTicks - inCallSettlesBefore}), '
        'total ticks $poseTicks, faults=${probe.faults.length}',
      );
    }

    probe.failIfFaulted('rapid compose churn');
  });
}
