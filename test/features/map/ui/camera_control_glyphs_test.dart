import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/widgets/hold_adjust_engine.dart';
import 'package:geo_social/features/map/ui/camera_control_glyphs.dart';
import 'package:geo_social/features/map/ui/hold_adjust_control.dart';

final _testConfig = HoldAdjustConfig(
  baseSensitivity: 1.0,
  zones: const [HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x')],
  range: const UnboundedRange(),
  minorTickValue: 1e9,
  majorTickValue: 1e9,
);

void main() {
  group('cameraGlyphSquare', () {
    test('given any canvas, then the square is centred in it and scales with '
        'it', () {
      final centre = cameraGlyphSquare(const Size(32, 32)).center;
      expect(centre.dx, closeTo(16, 1e-9));
      expect(centre.dy, closeTo(16, 1e-9));

      final big = cameraGlyphSquare(const Size(64, 64));
      expect(big.width, closeTo(64 * 0.64, 1e-9));
      expect(big.height, closeTo(64 * 0.68, 1e-9));
    });

    test(
      // Neither glyph's square can be retuned without the other following.
      'given a scale of 1, then it is the same square an unscaled call '
      'returns',
      () {
        expect(
          cameraGlyphSquare(const Size(32, 32), scale: 1.0),
          cameraGlyphSquare(const Size(32, 32)),
        );
      },
    );

    test('given a scale below 1, then the square shrinks about its own '
        'centre, keeping its aspect', () {
      const size = Size(32, 32);
      final full = cameraGlyphSquare(size);
      final half = cameraGlyphSquare(size, scale: 0.5);

      expect(half.center.dx, closeTo(full.center.dx, 1e-9));
      expect(half.center.dy, closeTo(full.center.dy, 1e-9));
      expect(half.width, closeTo(full.width / 2, 1e-9));
      expect(half.height, closeTo(full.height / 2, 1e-9));
    });
  });

  group('CompassGlyph', () {
    testWidgets(
      // 90, not 180: a mirrored rotation is indistinguishable at 180.
      'given a camera bearing, then the needle rotates by its inverse so the '
      'red tip points at north',
      (tester) async {
        const bearingDeg = 90.0;
        final bearing = ValueNotifier<double>(bearingDeg);
        addTearDown(bearing.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: CompassGlyph(bearingDegrees: bearing)),
          ),
        );

        final rotation = tester.widget<Transform>(
          find.descendant(
            of: find.byType(CompassGlyph),
            matching: find.byType(Transform),
          ),
        );
        // Transform.rotate builds a z-rotation matrix; its [0][1] entry is
        // sin(angle), which carries the sign the [1][1] cos entry loses.
        expect(
          rotation.transform.storage[1],
          closeTo(math.sin(-bearingDeg * math.pi / 180), 1e-9),
        );
      },
    );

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
      // Pins that t is derived over the 0-60° range. A divisor of 70 would map
      // tilt 60 and tilt 70 to different t values (~0.857 vs 1.0) and report a
      // repaint between them; clamping both to pitchAngle 60 means nothing
      // repaints past the top of the range.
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

  group('ZoomGlyph', () {
    testWidgets(
      'when rendered as a HoldAdjustControl icon, then it paints inside '
      'the button',
      (tester) async {
        final zoom = ValueNotifier<double>(14.5);
        addTearDown(zoom.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HoldAdjustControl(
                icon: ZoomGlyph(zoom: zoom, minZoom: 14.5, maxZoom: 22),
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
            matching: find.byType(ZoomGlyph),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(ZoomGlyph),
            matching: find.byType(CustomPaint),
          ),
          findsWidgets,
        );
      },
    );

    testWidgets(
      'when the zoom notifier changes, then the painter reports a repaint',
      (tester) async {
        final zoom = ValueNotifier<double>(14.5);
        addTearDown(zoom.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ZoomGlyph(zoom: zoom, minZoom: 14.5, maxZoom: 22),
            ),
          ),
        );

        CustomPainter painterOf() => tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(ZoomGlyph),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter!;

        final atMin = painterOf();

        zoom.value = 18;
        await tester.pump();

        expect(painterOf().shouldRepaint(atMin), isTrue);
      },
    );

    testWidgets(
      // A camera overshooting its own limits mid-gesture must not grow the
      // square past the extent the glyph advertises as full.
      'when zoom moves outside the supplied range, then the painter reports '
      'no further repaint at either end',
      (tester) async {
        final zoom = ValueNotifier<double>(22);
        addTearDown(zoom.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ZoomGlyph(zoom: zoom, minZoom: 14.5, maxZoom: 22),
            ),
          ),
        );

        CustomPainter painterOf() => tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(ZoomGlyph),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter!;

        final atMax = painterOf();

        zoom.value = 24;
        await tester.pump();

        expect(painterOf().shouldRepaint(atMax), isFalse);

        zoom.value = 14.5;
        await tester.pump();
        final atMin = painterOf();

        zoom.value = 12;
        await tester.pump();

        expect(painterOf().shouldRepaint(atMin), isFalse);
      },
    );
  });
}
