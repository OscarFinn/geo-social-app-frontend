import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/widgets/hold_adjust_engine.dart';
import 'package:geo_social/features/map/ui/hold_adjust_control.dart';

/// Short enough to keep widget tests fast; pinned explicitly rather than
/// relying on the widget's production default.
const _testHoldThreshold = Duration(milliseconds: 40);

final _testConfig = HoldAdjustConfig(
  baseSensitivity: 1.0,
  zones: const [
    HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
    HoldAdjustZone(thresholdPx: 80, multiplier: 0.5, label: '0.5x'),
  ],
  range: const UnboundedRange(),
  // Large enough that no test not explicitly about tick crossings ever
  // crosses one by accident.
  minorTickValue: 1e9,
  majorTickValue: 1e9,
);

// Pinned test defaults for the rail's own dimensions — deliberately not
// coupled to the widget's production defaults (see "tunables aren't test
// contracts").
const _testRailWidth = 40.0;
const _testRailLength = 160.0;

Widget _harness({
  required VoidCallback onTap,
  required ValueChanged<double> onValueChanged,
  HoldAdjustConfig? config,
  double startValue = 0,
  double railWidth = _testRailWidth,
  double railLength = _testRailLength,
  HoldAdjustSide side = HoldAdjustSide.rightEdge,
  // Both default false, matching the production default — pills are
  // debug/dev aids now, not shown unless a test explicitly opts in.
  bool showReadout = false,
  bool showZoneLabel = false,
  Duration holdThreshold = _testHoldThreshold,
  VoidCallback? onHoldBegin,
  VoidCallback? onHoldEnd,
}) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topRight,
      child: HoldAdjustControl(
        icon: const Icon(Icons.explore),
        onTap: onTap,
        onValueChanged: onValueChanged,
        valueFormatter: (v) => v.toStringAsFixed(0),
        readoutSizingTemplate: '999',
        showReadout: showReadout,
        showZoneLabel: showZoneLabel,
        config: config ?? _testConfig,
        getStartValue: () => startValue,
        holdThreshold: holdThreshold,
        railWidth: railWidth,
        railLength: railLength,
        side: side,
        onHoldBegin: onHoldBegin,
        onHoldEnd: onHoldEnd,
      ),
    ),
  ),
);

/// Much longer than any test's own pump durations, so a test using this
/// proves engagement came from the pan (drag-past-slop) route, not the
/// hold-past-threshold route timing out.
const _testLongHoldThreshold = Duration(seconds: 10);

/// Every `HapticFeedback.*` call this session recorded, in order — the
/// second [MethodCall.arguments] positional value is the
/// `'HapticFeedbackType.*'` string identifying which one fired (null for
/// plain `vibrate()`).
late List<MethodCall> _hapticCalls;

void main() {
  setUp(() {
    _hapticCalls = [];
    // HapticFeedback shares SystemChannels.platform with other framework
    // calls (e.g. SystemChrome.setApplicationSwitcherDescription, fired by
    // MaterialApp/Scaffold on every pump) — record calls (rather than just
    // swallowing them) so haptic-dispatch tests can assert on what fired,
    // filtered to just the vibrate method so those unrelated calls don't
    // pollute the count.
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            _hapticCalls.add(call);
          }
          return null;
        });
  });

  group('HoldAdjustControl tap', () {
    testWidgets(
      'when tapped briefly, then onTap fires and onValueChanged never does',
      (tester) async {
        var tapped = false;
        var changed = false;
        await tester.pumpWidget(
          _harness(
            onTap: () => tapped = true,
            onValueChanged: (_) => changed = true,
          ),
        );

        await tester.tap(find.byType(HoldAdjustControl));
        await tester.pump();

        expect(tapped, isTrue);
        expect(changed, isFalse);
      },
    );

    testWidgets('when tapped briefly, then no rail is ever shown', (
      tester,
    ) async {
      await tester.pumpWidget(_harness(onTap: () {}, onValueChanged: (_) {}));

      await tester.tap(find.byType(HoldAdjustControl));
      await tester.pump();

      expect(find.byKey(const Key('hold-adjust-rail')), findsNothing);
    });

    testWidgets(
      // Tap now fires through an InkWell rather than a standalone
      // TapGestureRecognizer — this pins that the count is exactly one, not
      // zero or doubled.
      'when tapped briefly, then onTap fires exactly once',
      (tester) async {
        var tapCount = 0;
        await tester.pumpWidget(
          _harness(onTap: () => tapCount++, onValueChanged: (_) {}),
        );

        await tester.tap(find.byType(HoldAdjustControl));
        await tester.pump();

        expect(tapCount, 1);
      },
    );
  });

  group('HoldAdjustControl hold', () {
    testWidgets('when held past the threshold, then the rail appears', (
      tester,
    ) async {
      await tester.pumpWidget(_harness(onTap: () {}, onValueChanged: (_) {}));

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(HoldAdjustControl)),
      );
      addTearDown(() async {
        if (tester.binding.hasScheduledFrame) await gesture.up();
      });
      await tester.pump(_testHoldThreshold + const Duration(milliseconds: 20));

      expect(find.byKey(const Key('hold-adjust-rail')), findsOneWidget);

      await gesture.up();
      await tester.pump();
    });

    testWidgets(
      // The ambient Overlay hands a non-positioned entry tight fullscreen
      // constraints, which force the rail to fill the screen unless they are
      // loosened before reaching its own SizedBox.
      'when held past the threshold, then the rail is exactly the '
      'configured rail size, not fullscreen',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            railWidth: _testRailWidth,
            railLength: _testRailLength,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        expect(
          tester.getSize(find.byKey(const Key('hold-adjust-rail'))),
          const Size(_testRailWidth, _testRailLength),
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      // Engaged tint is still driven straight from _engine != null, unaffected
      // by moving tap onto InkWell or the circle->square shape change — this
      // pins that it still renders.
      'when held past the threshold, then the button tints to its engaged '
      'color',
      (tester) async {
        await tester.pumpWidget(_harness(onTap: () {}, onValueChanged: (_) {}));

        Material buttonMaterial() => tester.widget<Material>(
          find.descendant(
            of: find.byType(HoldAdjustControl),
            matching: find.byWidgetPredicate(
              (w) => w is Material && w.shape is RoundedRectangleBorder,
            ),
          ),
        );

        final idleColor = buttonMaterial().color;

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        expect(buttonMaterial().color, isNot(idleColor));

        await gesture.up();
        await tester.pump();

        expect(buttonMaterial().color, idleColor);
      },
    );

    testWidgets(
      'when dragged vertically, then onValueChanged reports values matching '
      'the pinned config',
      (tester) async {
        final values = <double>[];
        await tester.pumpWidget(
          _harness(onTap: () {}, onValueChanged: values.add, startValue: 10),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        // Drag up 20px — screen-up increases the value; baseSensitivity 1.0
        // in the 1x zone means value moves by exactly 20.
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump();

        expect(values, [30]);

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'when pulled horizontally past a zone threshold, then the rail label '
      'changes',
      (tester) async {
        await tester.pumpWidget(
          _harness(onTap: () {}, onValueChanged: (_) {}, showZoneLabel: true),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        expect(
          tester
              .widget<Text>(find.byKey(const Key('hold-adjust-zone-label')))
              .data,
          '1x',
        );

        // Default side is rightEdge — pulling screen-left is "toward the
        // thumb's base" for a right-edge button.
        await gesture.moveBy(const Offset(-90, 0));
        await tester.pump();

        expect(
          tester
              .widget<Text>(find.byKey(const Key('hold-adjust-zone-label')))
              .data,
          '0.5x',
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets('when released, then the rail hides and stops emitting', (
      tester,
    ) async {
      final values = <double>[];
      await tester.pumpWidget(
        _harness(onTap: () {}, onValueChanged: values.add),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(HoldAdjustControl)),
      );
      await tester.pump(_testHoldThreshold + const Duration(milliseconds: 20));
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump();
      final countBeforeRelease = values.length;

      await gesture.up();
      await tester.pump();

      expect(find.byKey(const Key('hold-adjust-rail')), findsNothing);
      expect(values.length, countBeforeRelease);
    });

    testWidgets(
      // The button's InkWell owns tap; the RawGestureDetector owns only the
      // long press. This pins that the two still correctly disambiguate in
      // one gesture arena — a hold past the threshold must win over the
      // InkWell's tap, not fire both.
      'when held past the threshold and released without dragging, then '
      'onTap never fires',
      (tester) async {
        var tapCount = 0;
        await tester.pumpWidget(
          _harness(onTap: () => tapCount++, onValueChanged: (_) {}),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );
        expect(find.byKey(const Key('hold-adjust-rail')), findsOneWidget);

        await gesture.up();
        await tester.pump();

        expect(tapCount, 0);
      },
    );
  });

  group('HoldAdjustControl readout pill fixed width', () {
    testWidgets(
      'when the formatted readout changes length, then the pill size stays '
      'fixed',
      (tester) async {
        String formatter(double v) =>
            v < 100 ? 'N ${v.round()}°' : 'NW ${v.round()}°';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: HoldAdjustControl(
                  icon: const Icon(Icons.explore),
                  onTap: () {},
                  onValueChanged: (_) {},
                  valueFormatter: formatter,
                  readoutSizingTemplate: 'NW 315°',
                  showReadout: true,
                  config: _testConfig,
                  getStartValue: () => 0,
                  holdThreshold: _testHoldThreshold,
                ),
              ),
            ),
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        expect(
          tester
              .widget<Text>(find.byKey(const Key('hold-adjust-readout')))
              .data,
          'N 0°',
        );
        final shortSize = tester.getSize(
          find.byKey(const Key('hold-adjust-readout-pill')),
        );

        // Drag up 315px — 1x zone, baseSensitivity 1.0 — value -> 315.
        await gesture.moveBy(const Offset(0, -315));
        await tester.pump();

        expect(
          tester
              .widget<Text>(find.byKey(const Key('hold-adjust-readout')))
              .data,
          'NW 315°',
        );
        final longSize = tester.getSize(
          find.byKey(const Key('hold-adjust-readout-pill')),
        );

        expect(longSize, shortSize);

        await gesture.up();
        await tester.pump();
      },
    );
  });

  group('HoldAdjustControl pills', () {
    testWidgets(
      'when held with the default flags, then the rail appears with no '
      'pills',
      (tester) async {
        await tester.pumpWidget(_harness(onTap: () {}, onValueChanged: (_) {}));

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        expect(find.byKey(const Key('hold-adjust-rail')), findsOneWidget);
        expect(find.byKey(const Key('hold-adjust-readout-pill')), findsNothing);
        expect(find.byKey(const Key('hold-adjust-zone-label')), findsNothing);

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      // The overlay anchors by its own reported size (see
      // _HoldAdjustRailStack's doc comment), so a pill-dependent width would
      // offset a compass-like control ('NW 315°') and a pitch-like one ('60°')
      // differently despite identical railWidth/railGap. Pinning equal offsets
      // also pins that a given zone threshold means the same pull distance on
      // both.
      'given two controls with very different readoutSizingTemplate '
      'widths, when both are held with showReadout on, then their rails '
      'sit at identical offsets from their buttons',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  HoldAdjustControl(
                    key: const Key('control-a'),
                    icon: const Icon(Icons.explore),
                    onTap: () {},
                    onValueChanged: (_) {},
                    valueFormatter: (v) => v.toStringAsFixed(0),
                    readoutSizingTemplate: 'NW 315°',
                    showReadout: true,
                    config: _testConfig,
                    getStartValue: () => 0,
                    holdThreshold: _testHoldThreshold,
                  ),
                  HoldAdjustControl(
                    key: const Key('control-b'),
                    icon: const Icon(Icons.explore),
                    onTap: () {},
                    onValueChanged: (_) {},
                    valueFormatter: (v) => v.toStringAsFixed(0),
                    readoutSizingTemplate: '60°',
                    showReadout: true,
                    config: _testConfig,
                    getStartValue: () => 0,
                    holdThreshold: _testHoldThreshold,
                  ),
                ],
              ),
            ),
          ),
        );

        final gestureA = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('control-a'))),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );
        final buttonA = tester.getCenter(find.byKey(const Key('control-a')));
        final railA = tester.getCenter(
          find.byKey(const Key('hold-adjust-rail')),
        );
        final offsetA = railA.dx - buttonA.dx;
        await gestureA.up();
        await tester.pump();

        final gestureB = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('control-b'))),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );
        final buttonB = tester.getCenter(find.byKey(const Key('control-b')));
        final railB = tester.getCenter(
          find.byKey(const Key('hold-adjust-rail')),
        );
        final offsetB = railB.dx - buttonB.dx;
        await gestureB.up();
        await tester.pump();

        expect(offsetA, closeTo(offsetB, 0.01));
      },
    );
  });

  group('HoldAdjustControl side', () {
    testWidgets(
      'given side leftEdge, when pulled rightward, then it crosses zones '
      '(leftward does not)',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            side: HoldAdjustSide.leftEdge,
            showZoneLabel: true,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        // Leftward — away from centre for a left-edge button — must not
        // cross.
        await gesture.moveBy(const Offset(-90, 0));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('hold-adjust-zone-label')))
              .data,
          '1x',
        );

        // Rightward — toward centre — must cross. Net offset from press is
        // now +90.
        await gesture.moveBy(const Offset(180, 0));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('hold-adjust-zone-label')))
              .data,
          '0.5x',
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'given side leftEdge, when held, then the rail renders to the right '
      'of the button',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            side: HoldAdjustSide.leftEdge,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        final buttonCentre = tester.getCenter(find.byType(HoldAdjustControl));
        final railCentre = tester.getCenter(
          find.byKey(const Key('hold-adjust-rail')),
        );
        expect(railCentre.dx, greaterThan(buttonCentre.dx));

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'given side rightEdge, when pulled leftward, then it crosses zones '
      '(rightward does not)',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            side: HoldAdjustSide.rightEdge,
            showZoneLabel: true,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        // Rightward — away from centre for a right-edge button — must not
        // cross.
        await gesture.moveBy(const Offset(90, 0));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('hold-adjust-zone-label')))
              .data,
          '1x',
        );

        // Leftward — toward centre — must cross. Net offset from press is
        // now -90.
        await gesture.moveBy(const Offset(-180, 0));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('hold-adjust-zone-label')))
              .data,
          '0.5x',
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'given side rightEdge, when held, then the rail renders to the left '
      'of the button',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            side: HoldAdjustSide.rightEdge,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        final buttonCentre = tester.getCenter(find.byType(HoldAdjustControl));
        final railCentre = tester.getCenter(
          find.byKey(const Key('hold-adjust-rail')),
        );
        expect(railCentre.dx, lessThan(buttonCentre.dx));

        await gesture.up();
        await tester.pump();
      },
    );
  });

  group('HoldAdjustControl haptics', () {
    testWidgets(
      'when held past the threshold, then exactly one lightImpact fires '
      'before any drag movement',
      (tester) async {
        await tester.pumpWidget(_harness(onTap: () {}, onValueChanged: (_) {}));

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        expect(
          _hapticCalls
              .where((c) => c.arguments == 'HapticFeedbackType.lightImpact')
              .length,
          1,
        );
        expect(_hapticCalls, hasLength(1));

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      // Zone changes alone (no tick crossed) never fire a haptic — this
      // pins that with the production-default ladder, where selectionClick
      // is now the minor rung, a mere zone-boundary pull with huge tick
      // values still stays silent.
      'when a zone boundary is crossed with no tick crossed, then '
      'selectionClick never fires',
      (tester) async {
        await tester.pumpWidget(
          _harness(onTap: () {}, onValueChanged: (_) {}, showZoneLabel: true),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        // _testConfig's second zone starts at thresholdPx 80.
        await gesture.moveBy(const Offset(-90, 0));
        await tester.pump();

        expect(
          tester
              .widget<Text>(find.byKey(const Key('hold-adjust-zone-label')))
              .data,
          '0.5x',
        );
        expect(
          _hapticCalls.any(
            (c) => c.arguments == 'HapticFeedbackType.selectionClick',
          ),
          isFalse,
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      "when the value crosses a minor tick, then selectionClick fires "
      "(round-4 default, softer than round 3's lightImpact)",
      (tester) async {
        final config = HoldAdjustConfig(
          baseSensitivity: 1.0,
          zones: const [
            HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
          ],
          range: const UnboundedRange(),
          minorTickValue: 5,
          majorTickValue: 20,
        );
        await tester.pumpWidget(
          _harness(onTap: () {}, onValueChanged: (_) {}, config: config),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        // Drag up 6px -> value 6, crossing the minor tick at 5 (not the
        // major at 20).
        await gesture.moveBy(const Offset(0, -6));
        await tester.pump();

        expect(
          _hapticCalls.any(
            (c) => c.arguments == 'HapticFeedbackType.selectionClick',
          ),
          isTrue,
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'when the value crosses a major tick, then lightImpact fires (not '
      'selectionClick — the big bump replaces the little one)',
      (tester) async {
        final config = HoldAdjustConfig(
          baseSensitivity: 1.0,
          zones: const [
            HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
          ],
          range: const UnboundedRange(),
          minorTickValue: 5,
          majorTickValue: 20,
        );
        await tester.pumpWidget(
          _harness(onTap: () {}, onValueChanged: (_) {}, config: config),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        // Drag up 22px -> value 22, crossing the major tick at 20 (and the
        // minor ticks at 5/10/15/20 along the way). No selectionClick must
        // appear for this event — only the engage rung fired one so far,
        // and that's lightImpact, not selectionClick.
        await gesture.moveBy(const Offset(0, -22));
        await tester.pump();

        expect(
          _hapticCalls.any(
            (c) => c.arguments == 'HapticFeedbackType.selectionClick',
          ),
          isFalse,
        );
        expect(
          _hapticCalls
              .where((c) => c.arguments == 'HapticFeedbackType.lightImpact')
              .length,
          2, // engage + this major crossing
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      // Escalated one rung from round 3's heavyImpact per round-4 device
      // feedback ("harsh"/"tense") — mediumImpact is now the strongest rung.
      'when a hard stop is hit, then mediumImpact fires',
      (tester) async {
        final config = HoldAdjustConfig(
          baseSensitivity: 1.0,
          zones: const [
            HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
          ],
          range: const ClampedRange(0, 60),
          // Large enough that this test's overshoot can't also cross a tick,
          // keeping the two haptics independently observable.
          minorTickValue: 1e9,
          majorTickValue: 1e9,
        );
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            config: config,
            startValue: 50,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        // Drag up 20px -> unclamped 70, clamps to the max of 60.
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump();

        expect(
          _hapticCalls.any(
            (c) => c.arguments == 'HapticFeedbackType.mediumImpact',
          ),
          isTrue,
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      // Pitch's real config: the 60° stop sits exactly on a major tick by
      // construction (majorTickValue 20 divides evenly into 60). Arriving
      // there must fire the stop's mediumImpact only — not also the major
      // tick's lightImpact — a real bump isn't two bumps.
      "when a hard stop coincides with a major tick, then only mediumImpact "
      "fires, not the major tick's haptic too",
      (tester) async {
        final config = HoldAdjustConfig(
          baseSensitivity: 1.0,
          zones: const [
            HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
          ],
          range: const ClampedRange(0, 60),
          minorTickValue: 5,
          majorTickValue: 20,
        );
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            config: config,
            startValue: 55,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        // Drag up 10px -> unclamped 65, clamps to the max of 60 — which is
        // also a major tick (60 = 3 * 20).
        await gesture.moveBy(const Offset(0, -10));
        await tester.pump();

        expect(
          _hapticCalls.any(
            (c) => c.arguments == 'HapticFeedbackType.mediumImpact',
          ),
          isTrue,
        );
        // The engage rung already contributed one lightImpact; the major
        // tick's own lightImpact on the stop event must NOT also appear.
        expect(
          _hapticCalls
              .where((c) => c.arguments == 'HapticFeedbackType.lightImpact')
              .length,
          1,
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'when a custom haptic ladder overrides engage/minor/major, then each '
      'rung is honoured instead of the production defaults',
      (tester) async {
        final config = HoldAdjustConfig(
          baseSensitivity: 1.0,
          zones: const [
            HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
          ],
          range: const UnboundedRange(),
          minorTickValue: 5,
          majorTickValue: 20,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: HoldAdjustControl(
                  icon: const Icon(Icons.explore),
                  onTap: () {},
                  onValueChanged: (_) {},
                  valueFormatter: (v) => v.toStringAsFixed(0),
                  readoutSizingTemplate: '999',
                  config: config,
                  getStartValue: () => 0,
                  holdThreshold: _testHoldThreshold,
                  // Deliberately scrambled vs the production ladder so a
                  // match proves the override took effect, not coincidence.
                  engageHaptic: HoldAdjustHaptic.heavy,
                  minorHaptic: HoldAdjustHaptic.medium,
                  majorHaptic: HoldAdjustHaptic.selection,
                ),
              ),
            ),
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );
        expect(
          _hapticCalls.any(
            (c) => c.arguments == 'HapticFeedbackType.heavyImpact',
          ),
          isTrue,
        );

        // -> 6, crosses the minor tick at 5.
        await gesture.moveBy(const Offset(0, -6));
        await tester.pump();
        expect(
          _hapticCalls.any(
            (c) => c.arguments == 'HapticFeedbackType.mediumImpact',
          ),
          isTrue,
        );

        // -> 22, crosses the major tick at 20.
        await gesture.moveBy(const Offset(0, -16));
        await tester.pump();
        expect(
          _hapticCalls.any(
            (c) => c.arguments == 'HapticFeedbackType.selectionClick',
          ),
          isTrue,
        );

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'when a custom haptic ladder overrides the hard stop, then it is '
      'honoured too',
      (tester) async {
        final config = HoldAdjustConfig(
          baseSensitivity: 1.0,
          zones: const [
            HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
          ],
          range: const ClampedRange(0, 60),
          minorTickValue: 1e9,
          majorTickValue: 1e9,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: HoldAdjustControl(
                  icon: const Icon(Icons.explore),
                  onTap: () {},
                  onValueChanged: (_) {},
                  valueFormatter: (v) => v.toStringAsFixed(0),
                  readoutSizingTemplate: '999',
                  config: config,
                  getStartValue: () => 55,
                  holdThreshold: _testHoldThreshold,
                  // Silence every other rung so the stop's dispatch is the
                  // only thing that could possibly show up.
                  engageHaptic: HoldAdjustHaptic.none,
                  minorHaptic: HoldAdjustHaptic.none,
                  majorHaptic: HoldAdjustHaptic.none,
                  hardStopHaptic: HoldAdjustHaptic.selection,
                ),
              ),
            ),
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );
        expect(_hapticCalls, isEmpty); // engageHaptic: none

        await gesture.moveBy(const Offset(0, -20)); // clamps to 60
        await tester.pump();

        expect(_hapticCalls, hasLength(1));
        expect(
          _hapticCalls.single.arguments,
          'HapticFeedbackType.selectionClick',
        );

        await gesture.up();
        await tester.pump();
      },
    );
  });

  group('HoldAdjustControl either-or engagement', () {
    testWidgets('when the pointer moves past touch slop well before the hold '
        'threshold, then the rail engages via the pan route and values '
        'emit', (tester) async {
      final values = <double>[];
      await tester.pumpWidget(
        _harness(
          onTap: () {},
          onValueChanged: values.add,
          holdThreshold: _testLongHoldThreshold,
        ),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(HoldAdjustControl)),
      );
      // Well past any reasonable touch slop; no explicit pump(duration)
      // in between, so no fake-clock time elapses toward the (very long)
      // hold threshold — only the pan route can plausibly explain
      // engagement here.
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump();

      expect(find.byKey(const Key('hold-adjust-rail')), findsOneWidget);

      // The event that crosses touch slop wins the arena (onStart) but,
      // as everywhere else in Flutter's drag recognizers, doesn't also
      // carry a leftover onUpdate — that begins with the next move event,
      // simulated here as a second, realistic touch-move frame.
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump();
      expect(values, isNotEmpty);

      await gesture.up();
      await tester.pump();
    });

    testWidgets(
      'when the pointer stays still until the hold threshold, then the '
      'rail engages via the long-press route',
      (tester) async {
        await tester.pumpWidget(_harness(onTap: () {}, onValueChanged: (_) {}));

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        expect(find.byKey(const Key('hold-adjust-rail')), findsOneWidget);

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'when tapped briefly (no movement, no timeout), then it still resets '
      'and never engages via either route',
      (tester) async {
        var tapped = false;
        final values = <double>[];
        await tester.pumpWidget(
          _harness(
            onTap: () => tapped = true,
            onValueChanged: values.add,
            holdThreshold: _testLongHoldThreshold,
          ),
        );

        await tester.tap(find.byType(HoldAdjustControl));
        await tester.pump();

        expect(tapped, isTrue);
        expect(values, isEmpty);
        expect(find.byKey(const Key('hold-adjust-rail')), findsNothing);
      },
    );

    testWidgets(
      // The drag-start position is baselined post-slop (Flutter's default
      // DragStartBehavior.start reports the position where the recognizer
      // won the arena, not the original down position) — deliberately, so
      // engaging via a big first movement never counts the slop distance
      // itself as part of the emitted delta. This pins that a clean,
      // known movement immediately after engagement produces exactly its
      // own delta, not that plus a slop-sized jump.
      'given engagement via the pan route, when a further clean drag '
      'follows, then its value delta matches only that movement',
      (tester) async {
        final values = <double>[];
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: values.add,
            holdThreshold: _testLongHoldThreshold,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await gesture.moveBy(const Offset(0, -40)); // engages via pan
        await tester.pump();

        final countAfterEngageMove = values.length;
        final lastAfterEngageMove = values.isEmpty ? 0.0 : values.last;

        // A clean, known post-engage delta — baseSensitivity 1.0 in the 1x
        // zone means this alone should move the value by exactly 10.
        await gesture.moveBy(const Offset(0, -10));
        await tester.pump();

        expect(values.length, greaterThan(countAfterEngageMove));
        expect(values.last - lastAfterEngageMove, closeTo(10, 0.01));

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets('given engagement via the pan route, when it engages, then '
        'engageHaptic fires exactly once', (tester) async {
      await tester.pumpWidget(
        _harness(
          onTap: () {},
          onValueChanged: (_) {},
          holdThreshold: _testLongHoldThreshold,
        ),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(HoldAdjustControl)),
      );
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump();

      // _testConfig's tick values are huge, so this drag can't also fire
      // a minor/major tick haptic — only the engage rung's lightImpact
      // should appear, exactly once.
      expect(_hapticCalls, hasLength(1));
      expect(_hapticCalls.single.arguments, 'HapticFeedbackType.lightImpact');

      await gesture.up();
      await tester.pump();
    });
  });

  group('HoldAdjustControl hold lifecycle callbacks', () {
    testWidgets(
      'when held past the threshold, then onHoldBegin fires exactly once',
      (tester) async {
        var beginCount = 0;
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            onHoldBegin: () => beginCount++,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        addTearDown(() async {
          if (tester.binding.hasScheduledFrame) await gesture.up();
        });
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        expect(beginCount, 1);

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'when released after a hold, then onHoldEnd fires exactly once, '
      'paired with the one onHoldBegin call',
      (tester) async {
        var beginCount = 0;
        var endCount = 0;
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            onHoldBegin: () => beginCount++,
            onHoldEnd: () => endCount++,
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldAdjustControl)),
        );
        await tester.pump(
          _testHoldThreshold + const Duration(milliseconds: 20),
        );

        await gesture.up();
        await tester.pump();

        expect(beginCount, 1);
        expect(endCount, 1);
      },
    );

    testWidgets(
      'when tapped briefly, then neither onHoldBegin nor onHoldEnd fires',
      (tester) async {
        var beginCount = 0;
        var endCount = 0;
        await tester.pumpWidget(
          _harness(
            onTap: () {},
            onValueChanged: (_) {},
            onHoldBegin: () => beginCount++,
            onHoldEnd: () => endCount++,
          ),
        );

        await tester.tap(find.byType(HoldAdjustControl));
        await tester.pump();

        expect(beginCount, 0);
        expect(endCount, 0);
      },
    );
  });
}
