import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/features/map/ui/marker/connector_elbow.dart';
import 'package:geo_social/features/map/ui/marker/marker_style.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_connector_path.dart';

double _pathLength(Path path) =>
    path.computeMetrics().fold(0.0, (sum, m) => sum + m.length);

void main() {
  group('cardFrameSizeFor', () {
    test('a PhotoMarker routes against the photo frame size', () {
      expect(cardFrameSizeFor(const PhotoMarker(0)), kMarkerStyle.photoSize);
    });

    test('a TextMarker routes against the text frame size, resolved or not', () {
      expect(cardFrameSizeFor(const TextMarker(3)), kMarkerStyle.textSize);
      expect(cardFrameSizeFor(const TextMarker(null)), kMarkerStyle.textSize);
    });
  });

  group('connectorRouteFor -- routing decisions ported from the elbow solver', () {
    test(
      'a ground point straight below the card attaches to the bottom edge '
      'with one straight run',
      () {
        const form = TextMarker(1);
        const cardScreen = Offset(200, 50);
        const groundScreen = Offset(200, 300); // aligned in x

        final route = connectorRouteFor(form, cardScreen, groundScreen);
        final direct = decomposeConnectorElbow(
          groundScreen: groundScreen,
          cardScreen: cardScreen,
          frameSize: cardFrameSizeFor(form),
        );

        expect(route, isNotNull);
        expect(route!.pieces, direct); // routed identically to the solver
        expect(route.pieces.length, 2); // pointer + one run, no corner
        expect(route.pieces[1].part, ConnectorPart.verticalRun);
        expect(route.pieces[1].axis, const Offset(0, 1));
        expect(route.pieces[1].lengthPx, 250.0);
      },
    );

    test(
      'a ground point beside the card, level with it, attaches to the near '
      'side edge rather than top or bottom',
      () {
        const form = TextMarker(1);
        const cardScreen = Offset(200, 50);
        const groundScreen = Offset(500, 20); // clear of top/bottom, to the right

        final route = connectorRouteFor(form, cardScreen, groundScreen);
        final direct = decomposeConnectorElbow(
          groundScreen: groundScreen,
          cardScreen: cardScreen,
          frameSize: cardFrameSizeFor(form),
        );

        expect(route, isNotNull);
        expect(route!.pieces, direct);
        expect(route.pieces[1].part, ConnectorPart.horizontalRun);
        expect(route.pieces[1].axis, const Offset(1, 0));
      },
    );

    test(
      'a ground point above the card attaches to the top edge, not the '
      'bottom one a below-the-card case would pick',
      () {
        const form = TextMarker(1);
        const cardScreen = Offset(200, 100);
        const groundScreen = Offset(200, -50); // above the card, aligned in x

        final route = connectorRouteFor(form, cardScreen, groundScreen);
        final direct = decomposeConnectorElbow(
          groundScreen: groundScreen,
          cardScreen: cardScreen,
          frameSize: cardFrameSizeFor(form),
        );

        expect(route, isNotNull);
        expect(route!.pieces, direct);
        expect(route.pieces[1].part, ConnectorPart.verticalRun);
        expect(route.pieces[1].axis, const Offset(0, -1)); // heads upward
        expect(route.pieces[1].lengthPx, 94.0);
      },
    );

    test(
      'a ground point diagonally equidistant from two edges (a near corner '
      'tie) resolves to the earlier edge in routing order rather than the '
      'later one, matching the solver exactly',
      () {
        // A square frame makes the bottom- and right-edge attachments exactly
        // equidistant from a point offset equally beyond their shared corner.
        const form = PhotoMarker(0);
        const cardScreen = Offset(0, 0);
        const groundScreen = Offset(90, 50);

        final route = connectorRouteFor(form, cardScreen, groundScreen);
        final direct = decomposeConnectorElbow(
          groundScreen: groundScreen,
          cardScreen: cardScreen,
          frameSize: cardFrameSizeFor(form),
        );

        expect(route, isNotNull);
        expect(route!.pieces, direct);
        // A vertical first leg means the bottom edge won; a right-edge win
        // would start horizontal instead -- this is the tie-break itself.
        expect(route.pieces[1].part, ConnectorPart.verticalRun);
        expect(route.pieces[1].axis, const Offset(0, 1));
      },
    );

    test(
      'a ground point inside the card own rect suppresses the connector '
      'entirely, matching the solver',
      () {
        const form = TextMarker(1);
        const cardScreen = Offset(0, 0);
        const groundScreen = Offset(0, -20); // well inside the text frame

        expect(connectorRouteFor(form, cardScreen, groundScreen), isNull);
        expect(
          decomposeConnectorElbow(
            groundScreen: groundScreen,
            cardScreen: cardScreen,
            frameSize: cardFrameSizeFor(form),
          ),
          isEmpty,
        );
      },
    );
  });

  group('elbowPathFor', () {
    test('a straight run traces a path of exactly that length', () {
      const form = TextMarker(1);
      const cardScreen = Offset(200, 50);
      const groundScreen = Offset(200, 300);
      final route = connectorRouteFor(form, cardScreen, groundScreen)!;

      expect(_pathLength(elbowPathFor(route)), closeTo(250.0, 1e-6));
    });

    test(
      'a routed elbow with corners traces a path whose length matches its '
      'runs plus a quarter-circle arc per corner',
      () {
        const form = PhotoMarker(0);
        const cardScreen = Offset(0, 0);
        const groundScreen = Offset(90, 50);
        final route = connectorRouteFor(form, cardScreen, groundScreen)!;

        final expected = route.pieces
            .where((p) => p.part != ConnectorPart.trianglePointer)
            .fold<double>(
              0.0,
              (sum, p) => sum +
                  (p.part == ConnectorPart.corner
                      ? (math.pi / 2) * p.cornerRadiusPx
                      : p.lengthPx),
            );

        expect(_pathLength(elbowPathFor(route)), closeTo(expected, 0.5));
      },
    );
  });

  group('pointerPathFor', () {
    test(
      'the pointer sits centred on the card edge, protruding outward by the '
      'protrusion tunable, sized by the pointer width/height tunables',
      () {
        const form = TextMarker(1);
        const cardScreen = Offset(200, 50);
        const groundScreen = Offset(200, 300); // straight below -> bottom edge
        final route = connectorRouteFor(form, cardScreen, groundScreen)!;

        final bounds = pointerPathFor(route).getBounds();

        final halfW = kMarkerStyle.connectorPointerWidthPx / 2;
        final halfH = kMarkerStyle.connectorPointerHeightPx / 2;
        final centreY = cardScreen.dy + kMarkerStyle.connectorPointerProtrusionPx;
        expect(bounds.left, closeTo(cardScreen.dx - halfW, 1e-6));
        expect(bounds.right, closeTo(cardScreen.dx + halfW, 1e-6));
        expect(bounds.top, closeTo(centreY - halfH, 1e-6));
        expect(bounds.bottom, closeTo(centreY + halfH, 1e-6));
      },
    );
  });
}
