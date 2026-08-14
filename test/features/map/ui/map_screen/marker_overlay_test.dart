import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/features/map/ui/map_layer_style.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay_model.dart';

const _kSize = Size(400, 300);

MarkerOverlayModel _modelOf(List<String> ids) => MarkerOverlayModel(
  points: Float64List(ids.length * 2),
  entries: [
    for (var i = 0; i < ids.length; i++) MarkerEntry(id: ids[i], seedIdx: i),
  ],
);

Widget _harness(MarkerOverlayModel model, ValueListenable<Float64List?> proj) =>
    MaterialApp(
      home: Center(
        child: SizedBox(
          width: _kSize.width,
          height: _kSize.height,
          child: MarkerOverlay(model: model, projections: proj),
        ),
      ),
    );

void main() {
  group('visibleDotOffsets', () {
    test('one point in view becomes one offset, entry order preserved', () {
      final model = _modelOf(['a', 'b']);
      final projections = Float64List.fromList([10, 20, 30, 40]);

      final offsets = visibleDotOffsets(model, projections, _kSize);

      expect(offsets, [const Offset(10, 20), const Offset(30, 40)]);
    });

    test('a NaN pair (behind camera) is skipped', () {
      final model = _modelOf(['a', 'b']);
      final projections = Float64List.fromList([
        double.nan,
        double.nan,
        30,
        40,
      ]);

      final offsets = visibleDotOffsets(model, projections, _kSize);

      expect(offsets, [const Offset(30, 40)]);
    });

    test('a point past the cull margin is skipped', () {
      final model = _modelOf(['a']);
      final beyond = -kMarkerDotCullMarginPx - 1;
      final projections = Float64List.fromList([beyond, 0]);

      expect(visibleDotOffsets(model, projections, _kSize), isEmpty);
    });

    test('a point within the cull margin, off-canvas, is kept', () {
      final model = _modelOf(['a']);
      final justInside = -kMarkerDotCullMarginPx + 1;
      final projections = Float64List.fromList([justInside, 0]);

      expect(
        visibleDotOffsets(model, projections, _kSize),
        [Offset(justInside, 0)],
      );
    });

    test(
      'an entry whose index the projections buffer does not (yet) cover is '
      'skipped rather than throwing',
      () {
        final model = _modelOf(['a', 'b']);
        final projections = Float64List.fromList([10, 20]); // 'b' has no pair

        expect(visibleDotOffsets(model, projections, _kSize), [
          const Offset(10, 20),
        ]);
      },
    );
  });

  group('MarkerOverlay/MarkerDotPainter widget behaviour', () {
    testWidgets('null projections paints nothing', (tester) async {
      final model = _modelOf(['a']);
      final projections = ValueNotifier<Float64List?>(null);
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));

      expect(find.byType(MarkerOverlay), paintsNothing);
    });

    testWidgets('paints a dot per entry at its projected offset', (
      tester,
    ) async {
      final model = _modelOf(['a', 'b']);
      final projections = ValueNotifier<Float64List?>(
        Float64List.fromList([50, 60, 120, 80]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));

      expect(
        find.byType(MarkerOverlay),
        paints
          ..circle(
            x: 50,
            y: 60,
            radius: kMapLayerStyle.groundDotRadiusPx,
            color: kMapLayerStyle.groundDotColor,
          )
          ..circle(
            x: 120,
            y: 80,
            radius: kMapLayerStyle.groundDotRadiusPx,
            color: kMapLayerStyle.groundDotColor,
          ),
      );
    });

    testWidgets(
      'a later frame repaints from the same painter instance -- no widget '
      'rebuild on the frame-cadence path',
      (tester) async {
        final model = _modelOf(['a']);
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([10, 10]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));
        final painterBefore = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(MarkerOverlay),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter;

        projections.value = Float64List.fromList([200, 150]);
        await tester.pump();

        final painterAfter = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(MarkerOverlay),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter;

        // Same delegate object survived the value change: nothing above it
        // rebuilt, only CustomPaint's own repaint listener fired.
        expect(identical(painterBefore, painterAfter), isTrue);
        expect(
          find.byType(MarkerOverlay),
          paints
            ..circle(
              x: 200,
              y: 150,
              radius: kMapLayerStyle.groundDotRadiusPx,
              color: kMapLayerStyle.groundDotColor,
            ),
        );
      },
    );
  });
}
