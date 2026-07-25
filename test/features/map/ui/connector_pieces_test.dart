import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/ui/connector_elbow.dart';
import 'package:geo_social/features/map/ui/marker_style.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Radius and epsilon are pinned: every length below is the raw separation
  // less some multiple of the radius, so retuning either would otherwise
  // move numbers these assertions state outright.
  const style = MarkerStyle(
    connectorStrokeWidthPx: 4,
    connectorCornerRadiusPx: 10,
    connectorAlignmentEpsilonPx: 2,
  );

  List<ConnectorPiece> partsOf(
    List<ConnectorPiece> pieces,
    ConnectorPart part,
  ) => [
    for (final p in pieces)
      if (p.part == part) p,
  ];

  group('stepped elbow', () {
    // Ground below the card, stepping right: dy 120, dx 60.
    final pieces = decomposeConnectorElbow(
      groundScreen: const ui.Offset(100, 400),
      cardScreen: const ui.Offset(160, 280),
      style: style,
    );

    test('is two runs, one horizontal and two corners', () {
      expect(partsOf(pieces, ConnectorPart.verticalRun), hasLength(2));
      expect(partsOf(pieces, ConnectorPart.horizontalRun), hasLength(1));
      expect(partsOf(pieces, ConnectorPart.corner), hasLength(2));
    });

    test('both verticals are the same length, so one image serves both', () {
      final verticals = partsOf(pieces, ConnectorPart.verticalRun);
      expect(verticals[0].lengthPx, verticals[1].lengthPx);
    });

    test('a vertical spans half the drop less one corner radius', () {
      // The step sits at the midpoint, so each vertical covers dy/2, and the
      // corner eats a radius off the end that meets it.
      expect(partsOf(pieces, ConnectorPart.verticalRun).first.lengthPx, 50);
    });

    test('the horizontal spans the offset less a radius at each end', () {
      expect(partsOf(pieces, ConnectorPart.horizontalRun).single.lengthPx, 40);
    });

    test('runs sit on their own end of the step, corners between them', () {
      final verticals = partsOf(pieces, ConnectorPart.verticalRun)
        ..sort((a, b) => a.centreOffset.dy.compareTo(b.centreOffset.dy));
      // Offsets are relative to the ground point, y negative upward.
      expect(verticals.last.centreOffset.dx, 0);
      expect(verticals.first.centreOffset.dx, 60);
      expect(
        partsOf(pieces, ConnectorPart.horizontalRun).single.centreOffset,
        const ui.Offset(30, -60),
      );
    });

    test('corners sit at the two turns', () {
      final corners = partsOf(pieces, ConnectorPart.corner)
        ..sort((a, b) => a.centreOffset.dx.compareTo(b.centreOffset.dx));
      expect(corners.first.centreOffset, const ui.Offset(0, -60));
      expect(corners.last.centreOffset, const ui.Offset(60, -60));
    });

    test('the two corners turn opposite ways', () {
      final corners = partsOf(pieces, ConnectorPart.corner);
      expect(corners[0].rotationDegrees, isNot(corners[1].rotationDegrees));
    });
  });

  group('mirrored cases', () {
    test('stepping left produces the same lengths as stepping right', () {
      final right = decomposeConnectorElbow(
        groundScreen: const ui.Offset(100, 400),
        cardScreen: const ui.Offset(160, 280),
        style: style,
      );
      final left = decomposeConnectorElbow(
        groundScreen: const ui.Offset(100, 400),
        cardScreen: const ui.Offset(40, 280),
        style: style,
      );
      expect(
        partsOf(left, ConnectorPart.horizontalRun).single.lengthPx,
        partsOf(right, ConnectorPart.horizontalRun).single.lengthPx,
      );
      expect(
        partsOf(left, ConnectorPart.verticalRun).first.lengthPx,
        partsOf(right, ConnectorPart.verticalRun).first.lengthPx,
      );
    });

    test('a ground point above the card mirrors rather than breaking', () {
      // Pitch can put a seed further from the camera than its centroid, so
      // the ground point projects above the card.
      final pieces = decomposeConnectorElbow(
        groundScreen: const ui.Offset(100, 280),
        cardScreen: const ui.Offset(160, 400),
        style: style,
      );
      expect(partsOf(pieces, ConnectorPart.verticalRun), hasLength(2));
      expect(partsOf(pieces, ConnectorPart.corner), hasLength(2));
      expect(partsOf(pieces, ConnectorPart.verticalRun).first.lengthPx, 50);
    });

    test(
      'all four turn directions are covered across the sign combinations',
      () {
        final rotations = <double>{};
        for (final dx in [60.0, -60.0]) {
          for (final dy in [-120.0, 120.0]) {
            final pieces = decomposeConnectorElbow(
              groundScreen: const ui.Offset(100, 400),
              cardScreen: ui.Offset(100 + dx, 400 + dy),
              style: style,
            );
            rotations.addAll(
              partsOf(
                pieces,
                ConnectorPart.corner,
              ).map((c) => c.rotationDegrees),
            );
          }
        }
        expect(rotations, hasLength(4));
      },
    );
  });

  group('degenerate and clamped cases', () {
    test('within the alignment epsilon it is a single full-length run', () {
      final pieces = decomposeConnectorElbow(
        groundScreen: const ui.Offset(100, 400),
        cardScreen: const ui.Offset(101, 280),
        style: style,
      );
      expect(pieces, hasLength(1));
      expect(pieces.single.part, ConnectorPart.verticalRun);
      expect(pieces.single.lengthPx, 120);
      expect(pieces.single.centreOffset, const ui.Offset(0, -60));
    });

    test('a step shorter than two radii clamps rather than going negative', () {
      final pieces = decomposeConnectorElbow(
        groundScreen: const ui.Offset(100, 400),
        cardScreen: const ui.Offset(112, 280),
        style: style,
      );
      expect(
        partsOf(pieces, ConnectorPart.horizontalRun).single.lengthPx,
        greaterThanOrEqualTo(0),
      );
    });

    test('a drop shorter than two radii clamps the verticals', () {
      final pieces = decomposeConnectorElbow(
        groundScreen: const ui.Offset(100, 400),
        cardScreen: const ui.Offset(160, 388),
        style: style,
      );
      for (final run in partsOf(pieces, ConnectorPart.verticalRun)) {
        expect(run.lengthPx, greaterThanOrEqualTo(0));
      }
    });

    test('endpoints sharing a y do not produce negative verticals', () {
      final pieces = decomposeConnectorElbow(
        groundScreen: const ui.Offset(100, 300),
        cardScreen: const ui.Offset(160, 300),
        style: style,
      );
      for (final run in partsOf(pieces, ConnectorPart.verticalRun)) {
        expect(run.lengthPx, greaterThanOrEqualTo(0));
      }
    });
  });

  group('image reuse', () {
    test('run lengths quantise onto a shared bucket, rounded up', () {
      // Rounding up means a run over-reaches into the end that terminates
      // under the card or the ground dot, never leaving a gap at a corner.
      expect(quantiseRunLength(41, bucketPx: 8), 48);
      expect(quantiseRunLength(48, bucketPx: 8), 48);
      expect(quantiseRunLength(0, bucketPx: 8), 0);
    });

    test('two nearby lengths land on the same bucket', () {
      expect(
        quantiseRunLength(41, bucketPx: 8),
        quantiseRunLength(47, bucketPx: 8),
      );
    });
  });
}
