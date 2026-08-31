import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_region.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';

// Renders each entry as a distinguishable label so tests can assert the top.
Widget _testBuilder(
  BuildContext context,
  PanelEntry entry,
  ScrollController? scrollController,
) {
  final label = switch (entry) {
    ProfileEntry() => 'profile',
    FriendsEntry() => 'friends',
    UserProfileEntry(:final userId) => 'user:$userId',
    _ => 'other',
  };
  return Scaffold(body: Center(child: Text(label)));
}

Future<ProviderContainer> _pump(WidgetTester tester) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: PanelRegion(builder: _testBuilder)),
    ),
  );
  return container;
}

// The disabled-grabber test needs a policy override, so it builds its own
// container directly (matching the inline-overrides style used elsewhere in
// the suite) rather than threading a typed overrides list through `_pump`.
Future<ProviderContainer> _pumpWithoutGrabber(WidgetTester tester) async {
  final container = ProviderContainer(
    overrides: [
      panelUxPolicyProvider.overrideWithValue(
        const PanelUxPolicy(showGrabber: false),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: PanelRegion(builder: _testBuilder)),
    ),
  );
  return container;
}

void main() {
  group('PanelRegion', () {
    testWidgets('renders nothing when the stack is empty (browse)', (
      tester,
    ) async {
      await _pump(tester);
      expect(find.text('profile'), findsNothing);
      expect(find.byType(PopScope), findsNothing);
    });

    testWidgets('renders the top entry', (tester) async {
      final c = await _pump(tester);
      c.read(panelStackProvider.notifier).push(const ProfileEntry());
      await tester.pumpAndSettle();
      expect(find.text('profile'), findsOneWidget);
    });

    testWidgets('renders the new top after a push', (tester) async {
      final c = await _pump(tester);
      final n = c.read(panelStackProvider.notifier);
      n.push(const ProfileEntry());
      n.push(const FriendsEntry());
      await tester.pumpAndSettle();
      expect(find.text('friends'), findsOneWidget);
      expect(find.text('profile'), findsNothing);
    });

    testWidgets('system back pops one entry', (tester) async {
      final c = await _pump(tester);
      final n = c.read(panelStackProvider.notifier);
      n.push(const ProfileEntry());
      n.push(const FriendsEntry());
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(c.read(panelStackProvider), const [ProfileEntry()]);
      expect(find.text('profile'), findsOneWidget);
    });

    testWidgets('system back on the last entry collapses to browse', (
      tester,
    ) async {
      final c = await _pump(tester);
      c.read(panelStackProvider.notifier).push(const ProfileEntry());
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(c.read(panelStackProvider), isEmpty);
      expect(find.text('profile'), findsNothing);
    });

    // ── Panel identity ─────────────────────────────
    //
    // Replacing the top entry with a *different* entry of the same runtimeType
    // must be a fresh panel (new initState), never a silently-reused Element —
    // that reuse was the stale-cluster-list bug. Entry equality is value-based
    // (ClusterEntry by leaderId), so the key that decides "fresh vs reused" must
    // be the entry's value, not its position in the tree.

    ClusterEntry cluster(String leaderId) => ClusterEntry(
      leaderId: leaderId,
      memberIds: const [],
      lat: 0,
      lng: 0,
      leaderLat: 0,
      leaderLng: 0,
    );

    testWidgets(
      'swapping to a value-unequal entry of the same runtimeType re-initialises',
      (tester) async {
        final c = ProviderContainer();
        addTearDown(c.dispose);
        final initCounts = <String, int>{};
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              home: PanelRegion(
                builder: (context, entry, scrollController) {
                  final id = (entry as ClusterEntry).leaderId;
                  return _InitProbe(
                    probeId: id,
                    onInit: () => initCounts[id] = (initCounts[id] ?? 0) + 1,
                  );
                },
              ),
            ),
          ),
        );

        c.read(panelStackProvider.notifier).push(cluster('a'));
        await tester.pumpAndSettle();
        expect(initCounts['a'], 1);

        // A second, distinct cluster becomes the top directly (same runtimeType,
        // different leaderId) — without keying, Flutter's default reconciliation
        // would reuse the same Element/State since the built widget's own
        // runtimeType and key don't change, leaving 'b' unloaded.
        c.read(panelStackProvider.notifier).push(cluster('b'));
        await tester.pumpAndSettle();

        expect(initCounts['b'], 1);
        expect(initCounts['a'], 1); // unchanged — 'a' was not re-entered
      },
    );

    testWidgets(
      'an unrelated rebuild with the top entry unchanged does not re-initialise',
      (tester) async {
        final c = ProviderContainer();
        addTearDown(c.dispose);
        var inits = 0;

        Widget tree() => UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            home: PanelRegion(
              builder: (context, entry, scrollController) =>
                  _InitProbe(probeId: 'a', onInit: () => inits++),
            ),
          ),
        );

        await tester.pumpWidget(tree());
        c.read(panelStackProvider.notifier).push(cluster('a'));
        await tester.pumpAndSettle();
        expect(inits, 1);

        // Rebuild the whole tree from a new root widget instance with the
        // panel stack's top value unchanged (still ClusterEntry('a')) — an
        // equal entry must keep its Element, not remount.
        await tester.pumpWidget(tree());
        await tester.pumpAndSettle();

        expect(inits, 1);
      },
    );
  });

  // ── Grabber pill ───────────────────────────────
  //
  // Chrome floats over content rather than displacing it, so the pill lives
  // in PanelRegion — the one layer every panel body passes through,
  // including the cluster panel, which never touches PanelScaffold.
  group('grabber pill', () {
    testWidgets('shows over the top entry under the default policy', (
      tester,
    ) async {
      final c = await _pump(tester);
      c.read(panelStackProvider.notifier).push(const ProfileEntry());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('panel-grabber')), findsOneWidget);
    });

    testWidgets('is hidden when the policy disables it', (tester) async {
      final c = await _pumpWithoutGrabber(tester);
      c.read(panelStackProvider.notifier).push(const ProfileEntry());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('panel-grabber')), findsNothing);
    });

    testWidgets('does not render with an empty stack', (tester) async {
      await _pump(tester);
      expect(find.byKey(const Key('panel-grabber')), findsNothing);
    });
  });

  // ── Grabber pill drag ───────────────────────────
  //
  // A real drag surface for the host's sheet (map_screen.dart owns what the
  // callbacks actually do) — this only pins the wiring: drag reports deltas
  // and an end signal, a plain tap reports nothing.
  group('grabber pill drag', () {
    Future<ProviderContainer> pumpDraggable(
      WidgetTester tester, {
      required void Function(double) onGrabberDragUpdate,
      required VoidCallback onGrabberDragEnd,
    }) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: PanelRegion(
              builder: _testBuilder,
              onGrabberDragUpdate: onGrabberDragUpdate,
              onGrabberDragEnd: onGrabberDragEnd,
            ),
          ),
        ),
      );
      container.read(panelStackProvider.notifier).push(const ProfileEntry());
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('a vertical drag reports its cumulative delta and one end '
        'signal', (tester) async {
      var totalDelta = 0.0;
      var endCalls = 0;
      await pumpDraggable(
        tester,
        onGrabberDragUpdate: (delta) => totalDelta += delta,
        onGrabberDragEnd: () => endCalls++,
      );

      await tester.drag(
        find.byKey(const Key('panel-grabber')),
        const Offset(0, 50),
      );

      expect(totalDelta, moreOrLessEquals(50));
      expect(endCalls, 1);
    });

    testWidgets(
      'a plain tap (no movement) never reports a size-changing delta — no '
      'distinct tap behaviour is wired',
      (tester) async {
        var updateCalls = 0;
        await pumpDraggable(
          tester,
          onGrabberDragUpdate: (_) => updateCalls++,
          onGrabberDragEnd: () {},
        );

        await tester.tap(find.byKey(const Key('panel-grabber')));
        await tester.pump();

        // No onVerticalDragUpdate ever fires for a zero-distance gesture, so
        // the host never resizes the sheet from a tap — the drag end signal
        // may still fire (a bare vertical-drag recognizer accepts a trivial
        // zero-movement gesture), but with nothing having moved, the host's
        // own nearest-detent snap is a no-op back onto wherever it already was.
        expect(updateCalls, 0);
      },
    );
  });
}

class _InitProbe extends StatefulWidget {
  const _InitProbe({required this.probeId, required this.onInit});

  final String probeId;
  final VoidCallback onInit;

  @override
  State<_InitProbe> createState() => _InitProbeState();
}

class _InitProbeState extends State<_InitProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) =>
      Scaffold(body: Center(child: Text('probe:${widget.probeId}')));
}
