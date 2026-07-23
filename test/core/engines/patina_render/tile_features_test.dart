import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:vector_tile/vector_tile.dart';

import '../../../support/mvt_fixtures.dart';

// Tile (0,0) at zoom 1, so global mercator fraction = tile-local / extent *
// 0.5 exactly, on both axes — trivial to hand-verify.
TileFrame _testFrame({int extent = 10}) =>
    TileFrame(tileX: 0, tileY: 0, tileZoom: 1, extent: extent);

ClassifiedTileFeatures _classify(List<MvtLayerSpec> layers) {
  final bytes = buildMvtBytes(layers);
  return decodeTileFeaturesBytes(bytes, _testFrame());
}

void main() {
  group('building classification', () {
    test('a building polygon becomes a projected ring', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'building',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [2, 2],
                [8, 2],
                [8, 8],
                [2, 8],
              ],
            ),
          ],
        ),
      ]);
      expect(features.buildingRings, hasLength(1));
      final ring = features.buildingRings.first;
      // The vector_tile package's decodePolygon reverses each ring after
      // closing it — same vertices, reverse winding. Values are global
      // mercator fraction now (tile-local / extent * 0.5, see _testFrame),
      // not bitmap px — decode no longer knows about a bitmap at all.
      expect(ring, [0.1, 0.4, 0.4, 0.4, 0.4, 0.1, 0.1, 0.1]);
    });

    test('a non-polygon building feature is ignored', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'building',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.LINESTRING,
              points: [
                [2, 2],
                [8, 8],
              ],
            ),
          ],
        ),
      ]);
      expect(features.buildingRings, isEmpty);
    });
  });

  group('ground classification', () {
    test('landcover grass and wetland both bucket under grass', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'landcover',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [0, 0],
                [1, 0],
                [1, 1],
              ],
              properties: {'class': 'grass'},
            ),
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [2, 2],
                [3, 2],
                [3, 3],
              ],
              properties: {'class': 'wetland'},
            ),
          ],
        ),
      ]);
      expect(features.groundPolygonsByClass['grass'], hasLength(2));
      expect(features.groundPolygonsByClass.containsKey('wetland'), isFalse);
    });

    test('landcover wood buckets separately from grass', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'landcover',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [0, 0],
                [1, 0],
                [1, 1],
              ],
              properties: {'class': 'wood'},
            ),
          ],
        ),
      ]);
      expect(features.groundPolygonsByClass['wood'], hasLength(1));
      expect(features.groundPolygonsByClass.containsKey('grass'), isFalse);
    });

    test('landuse cemetery buckets under cemetery', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'landuse',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [0, 0],
                [1, 0],
                [1, 1],
              ],
              properties: {'class': 'cemetery'},
            ),
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [2, 2],
                [3, 2],
                [3, 3],
              ],
              properties: {'class': 'residential'},
            ),
          ],
        ),
      ]);
      expect(features.groundPolygonsByClass['cemetery'], hasLength(1));
      expect(features.groundPolygonsByClass.keys, ['cemetery']);
    });
  });

  group('water classification', () {
    test('a plain water polygon is included', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'water',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [0, 0],
                [1, 0],
                [1, 1],
              ],
            ),
          ],
        ),
      ]);
      expect(features.waterPolygons, hasLength(1));
    });

    test('a tunnel water feature is excluded', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'water',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [0, 0],
                [1, 0],
                [1, 1],
              ],
              properties: {'brunnel': 'tunnel'},
            ),
          ],
        ),
      ]);
      expect(features.waterPolygons, isEmpty);
    });

    test('an intermittent water feature is excluded', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'water',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [0, 0],
                [1, 0],
                [1, 1],
              ],
              properties: {'intermittent': '1'},
            ),
          ],
        ),
      ]);
      expect(features.waterPolygons, isEmpty);
    });

    test('waterway lines are included', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'waterway',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.LINESTRING,
              points: [
                [0, 0],
                [10, 10],
              ],
            ),
          ],
        ),
      ]);
      expect(features.waterwayLines, hasLength(1));
    });
  });

  group('transportation classification', () {
    test('a listed road class becomes a road line', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'transportation',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.LINESTRING,
              points: [
                [0, 0],
                [10, 10],
              ],
              properties: {'class': 'motorway'},
            ),
            const MvtFeatureSpec(
              type: VectorTileGeomType.LINESTRING,
              points: [
                [0, 0],
                [10, 10],
              ],
              properties: {'class': 'rail'},
            ),
          ],
        ),
      ]);
      expect(features.roadLinesByClass['motorway'], hasLength(1));
      expect(features.roadLinesByClass['rail'], hasLength(1));
    });

    test('an unlisted transportation class is dropped', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'transportation',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.LINESTRING,
              points: [
                [0, 0],
                [10, 10],
              ],
              properties: {'class': 'ferry'},
            ),
          ],
        ),
      ]);
      expect(features.roadLinesByClass, isEmpty);
    });

    test('a bridge polygon becomes a road-surface bridge fill', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'transportation',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [0, 0],
                [1, 0],
                [1, 1],
              ],
              properties: {'brunnel': 'bridge'},
            ),
          ],
        ),
      ]);
      expect(features.roadSurfacePolygonsByClass['bridge'], hasLength(1));
    });

    test('a pier polygon becomes a road-surface pier fill', () {
      final features = _classify([
        MvtLayerSpec(
          name: 'transportation',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [0, 0],
                [1, 0],
                [1, 1],
              ],
              properties: {'class': 'pier'},
            ),
          ],
        ),
      ]);
      expect(features.roadSurfacePolygonsByClass['pier'], hasLength(1));
    });
  });

  group('ClassifiedTileFeatures.merge', () {
    test('merges buckets from multiple tiles', () {
      final a = decodeTileFeaturesBytes(
        buildMvtBytes([
          MvtLayerSpec(
            name: 'building',
            features: [
              const MvtFeatureSpec(
                type: VectorTileGeomType.POLYGON,
                points: [
                  [0, 0],
                  [1, 0],
                  [1, 1],
                ],
              ),
            ],
          ),
        ]),
        _testFrame(),
      );
      final b = decodeTileFeaturesBytes(
        buildMvtBytes([
          MvtLayerSpec(
            name: 'building',
            features: [
              const MvtFeatureSpec(
                type: VectorTileGeomType.POLYGON,
                points: [
                  [2, 2],
                  [3, 2],
                  [3, 3],
                ],
              ),
            ],
          ),
        ]),
        _testFrame(),
      );
      final merged = ClassifiedTileFeatures.merge([a, b]);
      expect(merged.buildingRings, hasLength(2));
    });

    test('merging an empty list yields all-empty features', () {
      final merged = ClassifiedTileFeatures.merge(const []);
      expect(merged.buildingRings, isEmpty);
      expect(merged.roadLinesByClass, isEmpty);
      expect(merged.waterPolygons, isEmpty);
      expect(merged.waterwayLines, isEmpty);
      expect(merged.groundPolygonsByClass, isEmpty);
      expect(merged.roadSurfacePolygonsByClass, isEmpty);
    });
  });

  group('projectTileFeatures', () {
    // A box distinct from a bare fraction pass-through, so a bug that
    // forgot to apply it (or applied it only to some buckets) shows up.
    final box = MercatorBox(
      mxMin: 0,
      mxMax: 0.5,
      myMin: 0,
      myMax: 0.25,
      bitmapSizePx: 1000,
    );

    test('applies the box transform to every bucket', () {
      final mercatorFeatures = ClassifiedTileFeatures(
        buildingRings: [
          Float64List.fromList([0.1, 0.1, 0.2, 0.2]),
        ],
        roadLinesByClass: {
          'motorway': [
            Float64List.fromList([0.05, 0.05, 0.15, 0.1]),
          ],
        },
        waterPolygons: [
          Float64List.fromList([0.3, 0.2, 0.4, 0.25]),
        ],
        waterwayLines: [
          Float64List.fromList([0.0, 0.0, 0.5, 0.25]),
        ],
        groundPolygonsByClass: {
          'grass': [
            Float64List.fromList([0.2, 0.05, 0.25, 0.1]),
          ],
        },
        roadSurfacePolygonsByClass: {
          'bridge': [
            Float64List.fromList([0.4, 0.15, 0.45, 0.2]),
          ],
        },
      );

      final projected = projectTileFeatures(mercatorFeatures, box);

      Float64List expectedFor(Float64List mercatorPoints) {
        final out = Float64List(mercatorPoints.length);
        for (var i = 0; i < mercatorPoints.length; i += 2) {
          out[i] = box.pxX(mercatorPoints[i]);
          out[i + 1] = box.pxY(mercatorPoints[i + 1]);
        }
        return out;
      }

      expect(
        projected.buildingRings.single,
        expectedFor(mercatorFeatures.buildingRings.single),
      );
      expect(
        projected.roadLinesByClass['motorway']!.single,
        expectedFor(mercatorFeatures.roadLinesByClass['motorway']!.single),
      );
      expect(
        projected.waterPolygons.single,
        expectedFor(mercatorFeatures.waterPolygons.single),
      );
      expect(
        projected.waterwayLines.single,
        expectedFor(mercatorFeatures.waterwayLines.single),
      );
      expect(
        projected.groundPolygonsByClass['grass']!.single,
        expectedFor(mercatorFeatures.groundPolygonsByClass['grass']!.single),
      );
      expect(
        projected.roadSurfacePolygonsByClass['bridge']!.single,
        expectedFor(
          mercatorFeatures.roadSurfacePolygonsByClass['bridge']!.single,
        ),
      );
    });

    test('an all-empty features set projects to an all-empty features set', () {
      final projected = projectTileFeatures(
        const ClassifiedTileFeatures(),
        box,
      );
      expect(projected.buildingRings, isEmpty);
      expect(projected.roadLinesByClass, isEmpty);
      expect(projected.waterPolygons, isEmpty);
      expect(projected.waterwayLines, isEmpty);
      expect(projected.groundPolygonsByClass, isEmpty);
      expect(projected.roadSurfacePolygonsByClass, isEmpty);
    });

    test('a decoded tile\'s mercator fraction geometry projects onto a real '
        'box exactly like the box\'s own pxX/pxY', () {
      final mercator = _classify([
        MvtLayerSpec(
          name: 'building',
          features: [
            const MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [2, 2],
                [8, 2],
                [8, 8],
                [2, 8],
              ],
            ),
          ],
        ),
      ]);
      final realBox = MercatorBox.forLatLngBox(
        minLat: 51.49,
        maxLat: 51.51,
        minLng: -0.13,
        maxLng: -0.11,
        bitmapSizePx: 2048,
      );

      final projected = projectTileFeatures(mercator, realBox);

      final ring = mercator.buildingRings.single;
      final expected = Float64List(ring.length);
      for (var i = 0; i < ring.length; i += 2) {
        expected[i] = realBox.pxX(ring[i]);
        expected[i + 1] = realBox.pxY(ring[i + 1]);
      }
      expect(projected.buildingRings.single, expected);
    });
  });

  group('RoadWidthTable.roadWidthLogicalPx', () {
    const table = RoadWidthTable(
      stopsByClass: {
        'test': [RoadWidthStop(10, 2.0), RoadWidthStop(20, 10.0)],
      },
    );

    test('interpolates between two stops', () {
      expect(table.roadWidthLogicalPx('test', 15), closeTo(6.0, 1e-9));
      expect(table.roadWidthLogicalPx('test', 12), closeTo(3.6, 1e-9));
    });

    test('clamps below the first stop and above the last', () {
      expect(table.roadWidthLogicalPx('test', 5), closeTo(2.0, 1e-9));
      expect(table.roadWidthLogicalPx('test', 25), closeTo(10.0, 1e-9));
    });

    test('an unknown class has no width', () {
      expect(table.roadWidthLogicalPx('unknown', 15), 0);
    });
  });

  group('RoadWidthTable.bakedWidthBitmapPx', () {
    test('bakes a logical-px width into bitmap px at the settled zoom', () {
      const table = RoadWidthTable(
        stopsByClass: {
          'test': [RoadWidthStop(10, 2.0)],
        },
      );
      final baked = table.bakedWidthBitmapPx(
        roadClass: 'test',
        zoom: 10,
        latDeg: 0,
        quadWidthMetres: 1000,
        bitmapSizePx: 1000,
      );
      // 2.0px * (kMetresPerPixelEquatorZoom0Tile512 * cos(0) / 2^10) * (1000/1000)
      // = 2.0 * (78271.51696 / 1024) = 152.8740565625 — half the 256-tile
      // figure, pinning that the bake uses the 512px-tile constant.
      expect(baked, closeTo(152.8740565625, 1e-6));
    });

    test('bakes correctly off-equator, where latitude narrows the ground '
        'width per pixel', () {
      const table = RoadWidthTable(
        stopsByClass: {
          'test': [RoadWidthStop(12, 5.0)],
        },
      );
      final baked = table.bakedWidthBitmapPx(
        roadClass: 'test',
        zoom: 12,
        latDeg: 52,
        quadWidthMetres: 2000,
        bitmapSizePx: 1024,
      );
      // 5.0px * (78271.51696 * cos(52deg) / 2^12) * (1024/2000).
      expect(baked, closeTo(30.1179735047318, 1e-6));
    });
  });

  group('kDefaultRoadWidthStops production defaults', () {
    test('covers every classified road/rail class', () {
      const table = RoadWidthTable();
      const classes = [
        'motorway',
        'trunk',
        'primary',
        'secondary',
        'tertiary',
        'minor',
        'service',
        'path',
        'path_pedestrian',
        'rail',
      ];
      for (final cls in classes) {
        expect(
          table.stopsByClass.containsKey(cls),
          isTrue,
          reason: 'missing width stops for $cls',
        );
      }
    });

    test('path_pedestrian shares path\'s width band', () {
      const table = RoadWidthTable();
      expect(table.stopsByClass['path_pedestrian'], table.stopsByClass['path']);
    });

    test('motorway and trunk share one width band', () {
      const table = RoadWidthTable();
      expect(table.stopsByClass['motorway'], table.stopsByClass['trunk']);
    });
  });
}
