import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/widgets/hold_adjust_control.dart';
import 'package:geo_social/core/widgets/hold_adjust_engine.dart';
import 'package:geo_social/features/map/ui/camera_control_glyphs.dart';

final _testConfig = HoldAdjustConfig(
  baseSensitivity: 1.0,
  zones: const [HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x')],
  range: const UnboundedRange(),
  minorTickValue: 1e9,
  majorTickValue: 1e9,
);

void main() {
  group('CompassGlyph', () {
    testWidgets(
      'when rendered as a HoldAdjustControl icon, then it paints inside '
      'the button',
      (tester) async {
        final bearing = ValueNotifier<double>(0);
        addTearDown(bearing.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HoldAdjustControl(
                icon: CompassGlyph(bearingDegrees: bearing),
                onTap: () {},
                onValueChanged: (_) {},
                valueFormatter: (v) => v.toStringAsFixed(0),
                readoutSizingTemplate: '999',
                config: _testConfig,
                getStartValue: () => 0,
              ),
            ),
          ),
        );

        expect(
          find.descendant(
            of: find.byType(HoldAdjustControl),
            matching: find.byType(CompassGlyph),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(CompassGlyph),
            matching: find.byType(CustomPaint),
          ),
          findsWidgets,
        );
      },
    );

    testWidgets(
      // The needle shape itself never changes with bearing — only its
      // rotation does, applied via Transform.rotate around a fixed-shape
      // painter — so reactivity here shows up as the Transform's matrix
      // changing, not the painter reporting a repaint (its own fields, the
      // north/south colours, are constant).
      'when the bearing notifier changes, then the needle rotates',
      (tester) async {
        final bearing = ValueNotifier<double>(0);
        addTearDown(bearing.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: CompassGlyph(bearingDegrees: bearing)),
          ),
        );

        Matrix4 transformOf() => tester
            .widget<Transform>(
              find.descendant(
                of: find.byType(CompassGlyph),
                matching: find.byType(Transform),
              ),
            )
            .transform;

        final before = transformOf();

        bearing.value = 90;
        await tester.pump();

        final after = transformOf();

        expect(after, isNot(before));
      },
    );
  });

  group('PitchGlyph', () {
    testWidgets(
      'when rendered as a HoldAdjustControl icon, then it paints inside '
      'the button',
      (tester) async {
        final tilt = ValueNotifier<double>(0);
        addTearDown(tilt.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HoldAdjustControl(
                icon: PitchGlyph(tiltDegrees: tilt),
                onTap: () {},
                onValueChanged: (_) {},
                valueFormatter: (v) => v.toStringAsFixed(0),
                readoutSizingTemplate: '999',
                config: _testConfig,
                getStartValue: () => 0,
              ),
            ),
          ),
        );

        expect(
          find.descendant(
            of: find.byType(HoldAdjustControl),
            matching: find.byType(PitchGlyph),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(PitchGlyph),
            matching: find.byType(CustomPaint),
          ),
          findsWidgets,
        );
      },
    );

    testWidgets(
      'when the tilt notifier changes, then the painter reports a repaint',
      (tester) async {
        final tilt = ValueNotifier<double>(0);
        addTearDown(tilt.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PitchGlyph(tiltDegrees: tilt)),
          ),
        );

        final before = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(PitchGlyph),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter!;

        tilt.value = 45;
        await tester.pump();

        final after = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(PitchGlyph),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter!;

        expect(after.shouldRepaint(before), isTrue);
      },
    );

    testWidgets(
      // Pins that t is derived over our 0-60° range, not the reference
      // design's 0-70°: if the divisor were still 70, tilt 60 and tilt 70
      // would map to different t values (~0.857 vs 1.0) and the painter
      // would report a repaint between them. Ours clamps both to the same
      // pitchAngle (60), so no further repaint is needed past the top of
      // our range.
      'given the pitch range tops out at 60°, when tilt moves from 60 to '
      'beyond 60, then the painter reports no further repaint',
      (tester) async {
        final tilt = ValueNotifier<double>(60);
        addTearDown(tilt.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PitchGlyph(tiltDegrees: tilt)),
          ),
        );

        CustomPainter painterOf() => tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(PitchGlyph),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter!;

        final atSixty = painterOf();

        tilt.value = 70;
        await tester.pump();

        final beyondSixty = painterOf();

        expect(beyondSixty.shouldRepaint(atSixty), isFalse);
      },
    );
  });
}
