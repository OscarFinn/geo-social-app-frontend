/// Builds real MVT wire bytes (protobuf) for `tile_features_test.dart` —
/// round-trippable through `VectorTile.fromBytes` exactly like a fetched
/// tile, so classification tests exercise the same decode path production
/// does rather than a classifier-only abstraction. One ring/line per
/// feature (no multi-geometry) is all the classifier's tests need.
library;

import 'dart:typed_data';

import 'package:vector_tile/raw/raw_vector_tile.dart' as raw;
import 'package:vector_tile/util/command.dart';
import 'package:vector_tile/vector_tile.dart';

/// One fixture feature: [points] is tile-local `[x, y]` pairs for a single
/// ring (POLYGON, exterior only — not closed, the encoder appends
/// `ClosePath`) or a single line (LINESTRING). [properties] are baked as
/// string-valued tags, the only value type the classifier reads (`class`,
/// `brunnel`, `intermittent`).
class MvtFeatureSpec {
  const MvtFeatureSpec({
    required this.type,
    required this.points,
    this.properties = const {},
  });

  final VectorTileGeomType type;
  final List<List<int>> points;
  final Map<String, String> properties;
}

class MvtLayerSpec {
  const MvtLayerSpec({
    required this.name,
    required this.features,
    this.extent = 4096,
  });

  final String name;
  final List<MvtFeatureSpec> features;
  final int extent;
}

/// Encodes [layers] into a single tile's protobuf bytes.
Uint8List buildMvtBytes(List<MvtLayerSpec> layers) => raw.VectorTile(
  layers: [for (final l in layers) _buildRawLayer(l)],
).writeToBuffer();

raw.VectorTile_Layer _buildRawLayer(MvtLayerSpec spec) {
  final keys = <String>[];
  final values = <raw.VectorTile_Value>[];
  final keyIndex = <String, int>{};
  final valueIndex = <String, int>{};

  int keyIdxFor(String key) => keyIndex.putIfAbsent(key, () {
    keys.add(key);
    return keys.length - 1;
  });
  int valueIdxFor(String value) => valueIndex.putIfAbsent(value, () {
    values.add(raw.VectorTile_Value(stringValue: value));
    return values.length - 1;
  });

  final features = [
    for (final f in spec.features) _buildRawFeature(f, keyIdxFor, valueIdxFor),
  ];

  return raw.createVectorTileLayer(
    name: spec.name,
    extent: spec.extent,
    version: 2,
    keys: keys,
    values: values,
    features: features,
  );
}

raw.VectorTile_Feature _buildRawFeature(
  MvtFeatureSpec spec,
  int Function(String) keyIdxFor,
  int Function(String) valueIdxFor,
) {
  final tags = <int>[];
  spec.properties.forEach((k, v) {
    tags.add(keyIdxFor(k));
    tags.add(valueIdxFor(v));
  });

  return raw.createVectorTileFeature(
    tags: tags,
    type: spec.type.toRaw(),
    geometry: _encodeGeometry(spec.type, spec.points),
  );
}

/// MoveTo(1) + LineTo(n-1), closed with `ClosePath` for a polygon ring.
/// Verified against the package's own decoder: a single-ring polygon
/// decodes correctly regardless of winding, since `decodePolygon`'s
/// mid-loop CCW check never runs before the ring's own `ClosePath` (it only
/// gates whether a *second* ring starts a new polygon).
List<int> _encodeGeometry(VectorTileGeomType type, List<List<int>> points) {
  final cmds = <int>[];
  var prevX = 0;
  var prevY = 0;

  cmds.add((1 << 3) | CommandID.MoveTo);
  cmds.add(Command.zigZagEncode(points[0][0] - prevX));
  cmds.add(Command.zigZagEncode(points[0][1] - prevY));
  prevX = points[0][0];
  prevY = points[0][1];

  final rest = points.skip(1).toList();
  if (rest.isNotEmpty) {
    cmds.add((rest.length << 3) | CommandID.LineTo);
    for (final p in rest) {
      cmds.add(Command.zigZagEncode(p[0] - prevX));
      cmds.add(Command.zigZagEncode(p[1] - prevY));
      prevX = p[0];
      prevY = p[1];
    }
  }

  if (type == VectorTileGeomType.POLYGON) {
    cmds.add((1 << 3) | CommandID.ClosePath);
  }
  return cmds;
}
