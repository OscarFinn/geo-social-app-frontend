import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

/// Builds a one-row-per-call [NearPointColumns] test fixture; [flags]
/// defaults to public/not-friend/not-own/text-only (all-zero bits).
NearPointColumns _columns(
  List<({String id, double lat, double lng, int score, int publishedAt, int flags})>
  rows,
) {
  final n = rows.length;
  final ids = [for (final r in rows) r.id];
  final lats = Float64List(n);
  final lngs = Float64List(n);
  final scores = Int32List(n);
  final published = Int64List(n);
  final flags = Uint8List(n);
  for (var i = 0; i < n; i++) {
    lats[i] = rows[i].lat;
    lngs[i] = rows[i].lng;
    scores[i] = rows[i].score;
    published[i] = rows[i].publishedAt;
    flags[i] = rows[i].flags;
  }
  return NearPointColumns(
    ids: ids,
    lats: lats,
    lngs: lngs,
    scores: scores,
    publishedAtTimestamps: published,
    flags: flags,
  );
}

({String id, double lat, double lng, int score, int publishedAt, int flags})
_row({
  required String id,
  double lat = 51.5,
  double lng = -0.1,
  int score = 0,
  int publishedAt = 0,
  int flags = 0,
}) => (
  id: id,
  lat: lat,
  lng: lng,
  score: score,
  publishedAt: publishedAt,
  flags: flags,
);

void main() {
  group('NearPointColumns.operator []', () {
    test('reconstructs the row at the given index, unpacking flags', () {
      final cols = _columns([
        _row(id: 'a', lat: 1, lng: 2, score: 5, publishedAt: 100, flags: 0),
        // friend(bit0) + own(bit1) + visibility=2(friends, bits2-3) +
        // postType=1(bits4-5).
        _row(id: 'b', lat: 3, lng: 4, score: 9, publishedAt: 200, flags: 0x1B),
      ]);

      final a = cols[0];
      expect(a.id, 'a');
      expect(a.lat, 1);
      expect(a.lng, 2);
      expect(a.score, 5);
      expect(a.publishedAtUnix, 100);
      expect(a.isFriend, isFalse);
      expect(a.isOwn, isFalse);

      final b = cols[1];
      expect(b.id, 'b');
      expect(b.isFriend, isTrue);
      expect(b.isOwn, isTrue);
      expect(b.visibility, Visibility.values[2]);
      expect(b.postType, PostType.values[1]);
    });
  });

  group('NearPointColumns.filterWhere', () {
    test('keeps only rows for which the predicate is true, preserving order', () {
      final cols = _columns([
        _row(id: 'a', score: 1),
        _row(id: 'b', score: 2),
        _row(id: 'c', score: 3),
      ]);

      final kept = cols.filterWhere((i) => cols.scores[i] != 2);

      expect(kept.ids, ['a', 'c']);
      expect(kept.scores, [1, 3]);
    });

    test('returns the same instance when every row is kept', () {
      final cols = _columns([_row(id: 'a'), _row(id: 'b')]);

      final kept = cols.filterWhere((i) => true);

      expect(identical(kept, cols), isTrue);
    });

    test('produces an empty NearPointColumns when nothing is kept', () {
      final cols = _columns([_row(id: 'a'), _row(id: 'b')]);

      final kept = cols.filterWhere((i) => false);

      expect(kept.isEmpty, isTrue);
      expect(kept.length, 0);
    });
  });

  group('NearPointColumns.removeIds', () {
    test('drops rows whose id is in the given set', () {
      final cols = _columns([
        _row(id: 'a'),
        _row(id: 'b'),
        _row(id: 'c'),
      ]);

      final result = cols.removeIds({'b'});

      expect(result.ids, ['a', 'c']);
    });

    test('returns the same instance for an empty removal set', () {
      final cols = _columns([_row(id: 'a')]);

      final result = cols.removeIds(const {});

      expect(identical(result, cols), isTrue);
    });

    test('is a no-op when none of the given ids are present', () {
      final cols = _columns([_row(id: 'a'), _row(id: 'b')]);

      final result = cols.removeIds({'z'});

      expect(result.ids, ['a', 'b']);
    });
  });

  group('NearPointColumns.upsertAll', () {
    test('replaces an existing id in place and appends a new one', () {
      final cols = _columns([
        _row(id: 'a', score: 1),
        _row(id: 'b', score: 2),
      ]);
      final incoming = _columns([
        _row(id: 'a', score: 99), // replaces
        _row(id: 'c', score: 3), // appended
      ]);

      final result = cols.upsertAll(incoming);

      expect(result.ids, ['a', 'b', 'c']);
      expect(result.scores, [99, 2, 3]);
    });

    test('returns the same instance when the incoming columns are empty', () {
      final cols = _columns([_row(id: 'a')]);
      final result = cols.upsertAll(NearPointColumns.empty);

      expect(identical(result, cols), isTrue);
    });

    test('every field of a replaced row is overwritten, not just score', () {
      final cols = _columns([
        _row(id: 'a', lat: 1, lng: 1, score: 1, publishedAt: 1, flags: 0),
      ]);
      final incoming = _columns([
        _row(id: 'a', lat: 9, lng: 9, score: 9, publishedAt: 9, flags: 0x1B),
      ]);

      final result = cols.upsertAll(incoming);

      expect(result.lats, [9.0]);
      expect(result.lngs, [9.0]);
      expect(result.scores, [9]);
      expect(result.publishedAtTimestamps, [9]);
      expect(result.isFriend(0), isTrue);
    });

    test('upserting into an empty base just becomes the incoming columns', () {
      final incoming = _columns([_row(id: 'a'), _row(id: 'b')]);

      final result = NearPointColumns.empty.upsertAll(incoming);

      expect(result.ids, ['a', 'b']);
    });
  });

  group('ring-replace composition (filterWhere + upsertAll)', () {
    test('drops held points inside the annulus, then inserts the band', () {
      final held = _columns([
        _row(id: 'inside', score: 1),
        _row(id: 'outside', score: 2),
      ]);
      final band = _columns([_row(id: 'new', score: 3)]);
      final insideAnnulus = {'inside'};

      final result = held
          .filterWhere((i) => !insideAnnulus.contains(held.ids[i]))
          .upsertAll(band);

      expect(result.ids, ['outside', 'new']);
    });
  });
}
