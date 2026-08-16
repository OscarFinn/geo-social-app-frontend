import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/features/map/ui/map_screen/patina_cells.dart';

// Flat lat,lng pairs, FarCell.boundary's own convention. Deliberately
// asymmetric per pair so a swap can't pass by coincidence.
final _kHexBoundary = Float64List.fromList([
  51.1, -0.11, //
  51.2, -0.22,
  51.3, -0.33,
  51.4, -0.44,
  51.5, -0.55,
  51.6, -0.66,
]);

FarCell _cell(
  String cellId, {
  int patina = 0,
  int pulse = 0,
  Float64List? boundary,
}) => FarCell(
  cellId: cellId,
  pulse: pulse,
  patina: patina,
  friendIds: const [],
  lat: 51.35,
  lng: -0.385,
  boundary: boundary ?? _kHexBoundary,
);

void main() {
  group('patinaCellsFor — ring', () {
    test('swaps each lat,lng boundary pair into an lng,lat ring', () {
      final cells = patinaCellsFor([_cell('a')]);

      expect(cells.single.ring, [
        -0.11, 51.1, //
        -0.22, 51.2,
        -0.33, 51.3,
        -0.44, 51.4,
        -0.55, 51.5,
        -0.66, 51.6,
      ]);
    });

    test('keeps the boundary vertex count — no closing vertex added', () {
      final cells = patinaCellsFor([_cell('a')]);

      expect(cells.single.ring.length, _kHexBoundary.length);
    });

    test('maps a pentagon as readily as a hexagon', () {
      final pentagon = Float64List.fromList([
        1.0, 2.0, //
        3.0, 4.0,
        5.0, 6.0,
        7.0, 8.0,
        9.0, 10.0,
      ]);

      final cells = patinaCellsFor([_cell('a', boundary: pentagon)]);

      expect(cells.single.ring, [
        2.0, 1.0, //
        4.0, 3.0,
        6.0, 5.0,
        8.0, 7.0,
        10.0, 9.0,
      ]);
    });

    test('does not alias the source boundary', () {
      final boundary = Float64List.fromList(_kHexBoundary);
      final cells = patinaCellsFor([_cell('a', boundary: boundary)]);

      boundary[0] = 99.0;

      expect(cells.single.ring[1], 51.1);
    });
  });

  group('patinaCellsFor — strength', () {
    test('passes patina through as strength', () {
      final cells = patinaCellsFor([_cell('a', patina: 137)]);

      expect(cells.single.strength, 137);
    });

    test('carries the ends of the byte range', () {
      final cells = patinaCellsFor([
        _cell('a', patina: 0),
        _cell('b', patina: 255),
      ]);

      expect(cells.map((c) => c.strength), [0, 255]);
    });

    test('ignores pulse — patina alone drives strength', () {
      final cells = patinaCellsFor([_cell('a', patina: 12, pulse: 200)]);

      expect(cells.single.strength, 12);
    });
  });

  group('patinaCellsFor — set', () {
    test('empty far cells map to an empty list, which clears the field', () {
      expect(patinaCellsFor([]), isEmpty);
    });

    test('maps every cell, in the far list order', () {
      final cells = patinaCellsFor([
        _cell('a', patina: 1),
        _cell('b', patina: 2),
        _cell('c', patina: 3),
      ]);

      expect(cells.map((c) => c.strength), [1, 2, 3]);
    });

    test('does not filter or mask — every cell is pushed', () {
      final far = [for (var i = 0; i < 40; i++) _cell('cell-$i')];

      expect(patinaCellsFor(far), hasLength(40));
    });
  });
}
