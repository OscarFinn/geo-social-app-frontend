/// One settle's whole compute pass — MVT decode, classify, scene build —
/// collapsed into a single pure entry point designed to run under
/// `Isolate.run`: every field on [PatinaComposeInput] is a primitive,
/// `Uint8List`, or a plain data class over the same, so the call and its
/// [PatinaScene] result both round-trip the isolate boundary as a copy.
library;

import 'dart:typed_data';

import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_palette.dart';
import 'package:geo_social/core/engines/patina_render/patina_scene.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:vector_tile/vector_tile.dart';

/// MVT extent every layer in a MapTiler tile shares (the vector tile spec's
/// v2 default) — the single value [TileFrame] needs per tile, since
/// `tile_features.dart` projects a whole tile through one frame rather than
/// re-reading each layer's own `extent`.
const int kPatinaMvtExtent = 4096;

/// One fetched tile's raw MVT bytes plus its grid placement.
class PatinaComposeTile {
  const PatinaComposeTile({
    required this.bytes,
    required this.tileX,
    required this.tileY,
  });

  final Uint8List bytes;
  final int tileX;
  final int tileY;
}

/// Everything one compositor bitmap's compute pass needs, gathered on the UI
/// isolate and handed whole to [composePatinaScene] (typically via
/// `Isolate.run`).
class PatinaComposeInput {
  const PatinaComposeInput({
    required this.tiles,
    required this.tileZoom,
    required this.cells,
    required this.box,
    required this.palette,
    required this.settledZoom,
    this.roadWidths = const RoadWidthTable(),
  });

  final List<PatinaComposeTile> tiles;

  /// The fixed MVT fetch zoom [tiles] were fetched at — not [settledZoom].
  final int tileZoom;
  final List<FarCell> cells;
  final MercatorBox box;
  final PatinaPalette palette;

  /// The settled camera zoom road widths bake from.
  final double settledZoom;
  final RoadWidthTable roadWidths;
}

/// Decodes and classifies every tile in [PatinaComposeInput.tiles], merges
/// them into one whole-box [ClassifiedTileFeatures], then builds the
/// [PatinaScene] for [PatinaComposeInput.cells]/palette/zoom. Pure and
/// synchronous so a caller can run it inline (tests) or hand it straight to
/// `Isolate.run`.
PatinaScene composePatinaScene(PatinaComposeInput input) {
  final classified = ClassifiedTileFeatures.merge([
    for (final tile in input.tiles)
      classifyTile(
        VectorTile.fromBytes(bytes: tile.bytes),
        TileFrame(
          tileX: tile.tileX,
          tileY: tile.tileY,
          tileZoom: input.tileZoom,
          extent: kPatinaMvtExtent,
          box: input.box,
        ),
      ),
  ]);

  return buildPatinaScene(
    cells: input.cells,
    features: classified,
    box: input.box,
    palette: input.palette,
    settledZoom: input.settledZoom,
    roadWidths: input.roadWidths,
  );
}
