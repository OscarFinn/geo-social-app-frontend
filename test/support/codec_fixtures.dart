/// Loads the vendored `.bin`/`.json` golden fixture pairs from
/// `test/fixtures/codec/` and parses each sidecar into the same wire types
/// the decoder produces, so golden tests can assert decoder output against
/// it directly. See `tool/sync_codec_fixtures.sh` to re-vendor from the
/// backend and `backend/docs/map_wire_format.md` for the sidecar's source.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/codec/wire_types.dart';

const _fixturesDir = 'test/fixtures/codec';

/// One golden fixture: the raw encoded bytes plus its sidecar, parsed
/// lazily into wire types on access. A `null` getter result means the
/// section's tag was absent from the wire table (see each payload type's
/// doc comment for what absence means on that endpoint) — this mirrors the
/// mechanical null-vs-empty-list distinction the decoder itself makes, so
/// tests can assert on it directly rather than re-deriving it.
class CodecFixture {
  // Takes the public name `json` at call sites (Dart requires that for
  // named params even when assigned to a private field) but stores it
  // privately so callers go through the typed getters below.
  const CodecFixture({
    required this.name,
    required this.bytes,
    required Map<String, dynamic> json,
  }) : _json = json; // ignore: prefer_initializing_formals

  final String name;
  final Uint8List bytes;
  final Map<String, dynamic> _json;

  String get endpoint => _json['endpoint'] as String;
  int get version => _json['version'] as int;

  Map<String, dynamic> get _headerJson =>
      _json['header'] as Map<String, dynamic>;

  /// Full coordinate header, for v4/v5 fixtures. Do not call on a v6
  /// fixture — its sidecar header only has `baseTime`, see [baseTime].
  MapWireHeader get header =>
      MapWireHeader.fromJson(_headerJson, version: version);

  /// `base_time`, present on every endpoint's header including v6's
  /// slimmer one.
  int get baseTime => _headerJson['baseTime'] as int;

  List<NearPointRow>? get nearPoints => _listOrNull(
    _json['nearPoints'],
    (e) => NearPointRow.fromJson(e as Map<String, dynamic>),
  );

  List<FarCellRow>? get farCells => _listOrNull(
    _json['farCells'],
    (e) => FarCellRow.fromJson(e as Map<String, dynamic>),
  );

  List<PointStatRow>? get pointStats => _listOrNull(
    _json['pointStats'],
    (e) => PointStatRow.fromJson(e as Map<String, dynamic>),
  );

  List<String>? get removedPoints =>
      _listOrNull(_json['removedPoints'], (e) => e as String);

  List<String>? get removedCells =>
      _listOrNull(_json['removedCells'], (e) => e as String);
}

List<T>? _listOrNull<T>(dynamic value, T Function(dynamic) parse) {
  if (value == null) return null;
  return (value as List).map(parse).toList();
}

/// Reads fixture `name` (without extension) from `test/fixtures/codec/`.
/// Paths are relative to the package root, matching `flutter test`'s CWD.
CodecFixture loadCodecFixture(String name) {
  final bytes = File('$_fixturesDir/$name.bin').readAsBytesSync();
  final jsonText = File('$_fixturesDir/$name.json').readAsStringSync();
  final json = jsonDecode(jsonText) as Map<String, dynamic>;
  return CodecFixture(name: name, bytes: bytes, json: json);
}

/// All vendored fixture names, sorted, one per `.bin`/`.json` pair.
List<String> listCodecFixtureNames() {
  final names = Directory(_fixturesDir)
      .listSync()
      .whereType<File>()
      .map((f) => f.uri.pathSegments.last)
      .where((n) => n.endsWith('.bin'))
      .map((n) => n.substring(0, n.length - '.bin'.length))
      .toList();
  names.sort();
  return names;
}

/// All vendored fixtures whose name starts with `prefix` (e.g. `map_v4_`),
/// loaded and ready to decode.
List<CodecFixture> loadCodecFixturesWithPrefix(String prefix) => [
  for (final name in listCodecFixtureNames())
    if (name.startsWith(prefix)) loadCodecFixture(name),
];

/// Field-by-field comparison of decoded near points against a fixture's
/// expected rows. [NearPointRow] has no `==`, and coordinate equality must
/// stay exact (the sidecar is computed with the same float math as the
/// decoder) rather than approximate, so this doesn't delegate to a matcher.
void expectNearPointsEqual(
  List<NearPointRow> actual,
  List<NearPointRow> expected,
) {
  expect(actual.length, expected.length, reason: 'near point count');
  for (var i = 0; i < expected.length; i++) {
    final a = actual[i];
    final e = expected[i];
    expect(a.id, e.id, reason: 'near[$i].id');
    expect(a.isFriend, e.isFriend, reason: 'near[$i].isFriend');
    expect(a.isOwn, e.isOwn, reason: 'near[$i].isOwn');
    expect(a.lat, e.lat, reason: 'near[$i].lat');
    expect(a.lng, e.lng, reason: 'near[$i].lng');
    expect(a.postType, e.postType, reason: 'near[$i].postType');
    expect(
      a.publishedAtUnix,
      e.publishedAtUnix,
      reason: 'near[$i].publishedAtUnix',
    );
    expect(a.score, e.score, reason: 'near[$i].score');
    expect(a.visibility, e.visibility, reason: 'near[$i].visibility');
  }
}

void expectFarCellsEqual(List<FarCellRow>? actual, List<FarCellRow>? expected) {
  if (expected == null) {
    expect(actual, isNull, reason: 'far cells');
    return;
  }
  expect(actual, isNotNull, reason: 'far cells');
  expect(actual!.length, expected.length, reason: 'far cell count');
  for (var i = 0; i < expected.length; i++) {
    final a = actual[i];
    final e = expected[i];
    expect(a.cellId, e.cellId, reason: 'far[$i].cellId');
    expect(a.pulse, e.pulse, reason: 'far[$i].pulse');
    expect(a.patina, e.patina, reason: 'far[$i].patina');
    expect(a.friendIds, e.friendIds, reason: 'far[$i].friendIds');
  }
}

void expectPointStatsEqual(
  List<PointStatRow>? actual,
  List<PointStatRow>? expected,
) {
  if (expected == null) {
    expect(actual, isNull, reason: 'point stats');
    return;
  }
  expect(actual, isNotNull, reason: 'point stats');
  expect(actual!.length, expected.length, reason: 'point stat count');
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i].id, expected[i].id, reason: 'pointStats[$i].id');
    expect(actual[i].score, expected[i].score, reason: 'pointStats[$i].score');
  }
}
