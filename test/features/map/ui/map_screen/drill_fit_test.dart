import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/ui/map_screen/drill_fit.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_connector_path.dart'
    show cardFrameSizeFor;
import 'package:geo_social/features/map/ui/map_screen/marker_overlay.dart'
    show kMarkerCardFloatPx;
import 'package:geo_social/core/engines/map_render/scene_marker.dart'
    show PhotoMarker, TextMarker;
import 'package:map_patina/map_patina.dart'
    show FitBounds, Length, LngLat, MapShape, ShapeAlign;

NearPoint _seed(
  String id,
  PostType postType, {
  double lat = 0,
  double lng = 0,
}) => NearPoint(
  id: id,
  lat: lat,
  lng: lng,
  score: 0,
  publishedAt: DateTime.utc(2026, 1, 1),
  visibility: Visibility.public,
  isFriend: false,
  isOwn: false,
  postType: postType,
);

MarkerCluster _cluster({
  required String id,
  required PostType postType,
  required ({double lat, double lng}) centroid,
  ({double lat, double lng})? seedAt,
}) => MarkerCluster(
  leader: _seed(
    id,
    postType,
    lat: (seedAt ?? centroid).lat,
    lng: (seedAt ?? centroid).lng,
  ),
  count: 1,
  radiusMetres: 100,
  spread: 0,
  memberIds: [id],
  hull: const [],
  centroid: centroid,
);

/// A polygon from flat lng/lat pairs, aligned inside as every pushed
/// polygon is.
MapShape _polygon(List<double> ring, {double brushM = 5}) => MapShape.polygon([
  for (var i = 0; i < ring.length; i += 2) LngLat(ring[i], ring[i + 1]),
]).adjust(brush: Length.metres(brushM));

void main() {
  group('drillFitCards', () {
    test('one box per cluster, anchored on its centroid', () {
      final cards = drillFitCards([
        _cluster(
          id: 'a',
          postType: PostType.textOnly,
          centroid: (lat: 1, lng: 2),
        ),
        _cluster(
          id: 'b',
          postType: PostType.camera,
          centroid: (lat: 3, lng: 4),
        ),
      ]);

      expect(cards, hasLength(2));
      expect(cards[0].lng, 2);
      expect(cards[0].lat, 1);
      expect(cards[1].lng, 4);
      expect(cards[1].lat, 3);
    });

    test('box size derives from the card frame plus the float', () {
      final text = drillFitCards([
        _cluster(
          id: 'a',
          postType: PostType.textOnly,
          centroid: (lat: 0, lng: 0),
        ),
      ]).single;
      final textFrame = cardFrameSizeFor(const TextMarker());
      expect(text.width, textFrame.width);
      expect(text.height, textFrame.height + kMarkerCardFloatPx);

      final photo = drillFitCards([
        _cluster(
          id: 'b',
          postType: PostType.camera,
          centroid: (lat: 0, lng: 0),
        ),
      ]).single;
      final photoFrame = cardFrameSizeFor(const PhotoMarker());
      expect(photo.width, photoFrame.width);
      expect(photo.height, photoFrame.height + kMarkerCardFloatPx);
    });

    test('no clusters gives no boxes', () {
      expect(drillFitCards(const []), isEmpty);
    });
  });

  group('drillCaptureCards', () {
    const bounds = FitBounds(minLng: -1, minLat: -2, maxLng: 3, maxLat: 4);

    test('one stand-in on each corner of the box', () {
      final cards = drillCaptureCards(bounds);
      expect(cards, hasLength(4));
      expect(
        {for (final c in cards) (c.lng, c.lat)},
        {(-1.0, -2.0), (3.0, -2.0), (3.0, 4.0), (-1.0, 4.0)},
      );
    });

    test('sized to the largest card any post type can produce', () {
      final text = cardFrameSizeFor(const TextMarker());
      final photo = cardFrameSizeFor(const PhotoMarker());
      final widest = text.width > photo.width ? text.width : photo.width;
      final tallest = text.height > photo.height ? text.height : photo.height;

      for (final card in drillCaptureCards(bounds)) {
        expect(card.width, widest);
        expect(card.height, tallest + kMarkerCardFloatPx);
      }
    });

    test('never smaller than a real card the second move will carry', () {
      final standIn = drillCaptureCards(bounds).first;
      final real = drillFitCards([
        _cluster(
          id: 'a',
          postType: PostType.textOnly,
          centroid: (lat: 0, lng: 0),
        ),
        _cluster(
          id: 'b',
          postType: PostType.camera,
          centroid: (lat: 0, lng: 0),
        ),
      ]);
      for (final card in real) {
        expect(standIn.width, greaterThanOrEqualTo(card.width));
        expect(standIn.height, greaterThanOrEqualTo(card.height));
      }
    });
  });

  group('drillFitBounds', () {
    test('covers every seed', () {
      final bounds = drillFitBounds(
        shapes: const [],
        clusters: [
          _cluster(
            id: 'a',
            postType: PostType.textOnly,
            centroid: (lat: 0, lng: 0),
            seedAt: (lat: -1, lng: -2),
          ),
          _cluster(
            id: 'b',
            postType: PostType.textOnly,
            centroid: (lat: 0, lng: 0),
            seedAt: (lat: 3, lng: 4),
          ),
        ],
      )!;

      expect(bounds.minLng, -2);
      expect(bounds.maxLng, 4);
      expect(bounds.minLat, -1);
      expect(bounds.maxLat, 3);
    });

    test('a polygon aligned inside contributes its ring untouched', () {
      final bounds = drillFitBounds(
        shapes: [
          _polygon([-1, -1, 1, -1, 1, 1, -1, 1], brushM: 500),
        ],
        clusters: const [],
      )!;

      expect(bounds.minLng, -1);
      expect(bounds.maxLng, 1);
      expect(bounds.minLat, -1);
      expect(bounds.maxLat, 1);
    });

    test('a circle grows past its single ring point by the brush', () {
      const brushM = 1000.0;
      final bounds = drillFitBounds(
        shapes: [MapShape.circle(const LngLat(0, 0), Length.metres(brushM))],
        clusters: const [],
      )!;

      expect(bounds.minLng, lessThan(0));
      expect(bounds.maxLng, greaterThan(0));
      expect(bounds.minLat, lessThan(0));
      expect(bounds.maxLat, greaterThan(0));
      // At the equator a degree of lat and lng are the same length, so a
      // circle's box is square there.
      expect(bounds.maxLng, closeTo(bounds.maxLat, 1e-9));
    });

    test('a capsule grows past both its ring points by the brush', () {
      final capsule = MapShape.capsule(
        start: const LngLat(-1, 0),
        end: const LngLat(1, 0),
        radius: const Length.metres(1000),
      );
      final bounds = drillFitBounds(shapes: [capsule], clusters: const [])!;

      expect(bounds.minLng, lessThan(-1));
      expect(bounds.maxLng, greaterThan(1));
      expect(bounds.minLat, lessThan(0));
      expect(bounds.maxLat, greaterThan(0));
    });

    test('a shape not aligned inside grows by the brush', () {
      final ring = [-1.0, -1.0, 1.0, -1.0, 1.0, 1.0, -1.0, 1.0];
      final inside = drillFitBounds(
        shapes: [_polygon(ring, brushM: 1000)],
        clusters: const [],
      )!;
      final outside = drillFitBounds(
        shapes: [
          _polygon(ring, brushM: 1000).adjust(align: ShapeAlign.outside),
        ],
        clusters: const [],
      )!;

      expect(outside.maxLng, greaterThan(inside.maxLng));
    });

    test('unions shapes and seeds together', () {
      final bounds = drillFitBounds(
        shapes: [
          _polygon([-1, -1, 1, -1, 1, 1, -1, 1], brushM: 0),
        ],
        clusters: [
          _cluster(
            id: 'a',
            postType: PostType.textOnly,
            centroid: (lat: 0, lng: 0),
            seedAt: (lat: 9, lng: -9),
          ),
        ],
      )!;

      expect(bounds.minLng, -9);
      expect(bounds.maxLng, 1);
      expect(bounds.minLat, -1);
      expect(bounds.maxLat, 9);
    });

    test('nothing to fit gives null', () {
      expect(drillFitBounds(shapes: const [], clusters: const []), isNull);
    });

    test('a single seed with no shape has no span, so gives null', () {
      final bounds = drillFitBounds(
        shapes: const [],
        clusters: [
          _cluster(
            id: 'a',
            postType: PostType.textOnly,
            centroid: (lat: 0, lng: 0),
            seedAt: (lat: 1, lng: 1),
          ),
        ],
      );
      expect(bounds, isNull);
    });
  });
}
