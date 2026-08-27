import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/features/map/ui/camera_controls_column.dart';
import 'package:geo_social/features/map/ui/hold_adjust_control.dart';

Widget _harness({
  required HoldAdjustSide side,
  required ValueChanged<double> onCompassDrag,
}) => MaterialApp(
  home: Scaffold(
    // CameraControlsColumn's build() is a Positioned, which needs a Stack
    // ancestor — its production home in map_screen.dart's own Stack.
    body: Stack(
      children: [
        CameraControlsColumn(
          bearingDegrees: ValueNotifier(0),
          zoom: ValueNotifier(kInitialZoom),
          tiltDegrees: ValueNotifier(0),
          onCompassTap: () {},
          onCompassDrag: onCompassDrag,
          compassHoldStart: () => 0.0,
          onZoomTap: () {},
          onZoomDrag: (_) {},
          zoomHoldStart: () => kInitialZoom,
          onPitchTap: () {},
          onPitchDrag: (_) {},
          pitchHoldStart: () => 0.0,
          onRecentre: () {},
          side: side,
        ),
      ],
    ),
  ),
);

void main() {
  group('CameraControlsColumn compass side-dependence', () {
    testWidgets(
      'given side leftEdge, when the compass is dragged down, then the '
      'bearing delta is positive',
      (tester) async {
        final values = <double>[];
        await tester.pumpWidget(
          _harness(side: HoldAdjustSide.leftEdge, onCompassDrag: values.add),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('control-compass'))),
        );
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
        await gesture.moveBy(const Offset(0, 40));
        await tester.pump();

        expect(values.last, greaterThan(0));

        await gesture.up();
        await tester.pump();
      },
    );

    testWidgets(
      'given side rightEdge, when the compass is dragged down, then the '
      'bearing delta is negative',
      (tester) async {
        final values = <double>[];
        await tester.pumpWidget(
          _harness(side: HoldAdjustSide.rightEdge, onCompassDrag: values.add),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('control-compass'))),
        );
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
        await gesture.moveBy(const Offset(0, 40));
        await tester.pump();

        expect(values.last, lessThan(0));

        await gesture.up();
        await tester.pump();
      },
    );
  });
}
