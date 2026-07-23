/// One settle's whole compute pass — MVT decode, classify, project, scene
/// build — collapsed into a single pure entry point designed to run under
/// `Isolate.run`: every field on [PatinaComposeInput] is a primitive,
/// `Uint8List`, or a plain data class over the same, so the call and its
/// [PatinaComposeOutput] result both round-trip the isolate boundary as a
/// copy.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_scene.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';

/// MVT extent every layer in a MapTiler tile shares (the vector tile spec's
/// v2 default) — the single value [TileFrame] needs per tile, since
/// `tile_features.dart` projects a whole tile through one frame rather than
/// re-reading each layer's own `extent`.
const int kPatinaMvtExtent = 4096;

/// One tile this compose pass needs — either its raw MVT [bytes] (a decode-
/// cache miss, must be decoded this pass via [decodeTileFeaturesBytes]) or
/// its already-[decoded] mercator-fraction features (a cache hit, decode
/// skipped entirely). The two named constructors make "exactly one of the
/// two" a type-level guarantee rather than a nullable-both-fields ambiguity.
class PatinaComposeTile {
  const PatinaComposeTile.raw({
    required this.tileX,
    required this.tileY,
    required this.bytes,
  }) : decoded = null;

  const PatinaComposeTile.decoded({
    required this.tileX,
    required this.tileY,
    required this.decoded,
  }) : bytes = null;

  final int tileX;
  final int tileY;
  final Uint8List? bytes;
  final ClassifiedTileFeatures? decoded;
}

/// Grid coordinate key for [PatinaComposeOutput.decodedTiles] — the input's
/// [PatinaComposeInput.tileZoom] is fixed for a whole compose pass, so (x, y)
/// alone identifies a tile.
typedef TileKey = ({int tileX, int tileY});

/// Everything one compositor bitmap's compute pass needs, gathered on the UI
/// isolate and handed whole to [composePatinaScene] (typically via
/// `Isolate.run`).
class PatinaComposeInput {
  const PatinaComposeInput({
    required this.tiles,
    required this.tileZoom,
    required this.cells,
    required this.box,
    required this.transform,
    required this.originals,
    required this.referenceHueDeg,
    required this.settledZoom,
    this.roadWidths = const RoadWidthTable(),
  });

  final List<PatinaComposeTile> tiles;

  /// The fixed MVT fetch zoom [tiles] were fetched at — not [settledZoom].
  final int tileZoom;
  final List<FarCell> cells;
  final MercatorBox box;
  final PatinaTransform transform;

  /// Every classified feature class's own original sRGB colour —
  /// [PatinaTransform.resolveCellPaint]'s own `originals` argument, threaded
  /// through unchanged for every cell this pass builds.
  final Map<String, ui.Color> originals;

  /// The reference hue [transform] blends every class's target hue against
  /// (see [PatinaTransform.transform]) — in production, the loaded style's
  /// own background hue.
  final double referenceHueDeg;

  /// The settled camera zoom road widths bake from.
  final double settledZoom;
  final RoadWidthTable roadWidths;
}

/// One compose pass's result: the paint-ready [scene] plus every tile this
/// pass decoded fresh (bytes → mercator-fraction features), keyed by grid
/// coordinate — what the caller (the settle-driven pipeline) folds into its
/// own main-isolate decode cache for the next compose to read back as
/// [PatinaComposeTile.decoded].
class PatinaComposeOutput {
  const PatinaComposeOutput({required this.scene, required this.decodedTiles});

  final PatinaScene scene;
  final Map<TileKey, ClassifiedTileFeatures> decodedTiles;
}

/// Decodes every raw tile in [PatinaComposeInput.tiles] (a decode-cache miss
/// — an already-[PatinaComposeTile.decoded] tile skips straight past this),
/// merges every tile's mercator-fraction features into one whole-box
/// [ClassifiedTileFeatures], projects that onto [PatinaComposeInput.box],
/// then builds the [PatinaScene] for [PatinaComposeInput.cells], transforming
/// colour through [PatinaComposeInput.transform]/`originals`/`referenceHueDeg`.
/// Pure and synchronous so a caller can run it inline (tests) or hand it
/// straight to `Isolate.run`.
PatinaComposeOutput composePatinaScene(PatinaComposeInput input) {
  final decodedTiles = <TileKey, ClassifiedTileFeatures>{};
  final mercatorParts = <ClassifiedTileFeatures>[];

  for (final tile in input.tiles) {
    final bytes = tile.bytes;
    final ClassifiedTileFeatures mercatorFeatures;
    if (bytes != null) {
      mercatorFeatures = decodeTileFeaturesBytes(
        bytes,
        TileFrame(
          tileX: tile.tileX,
          tileY: tile.tileY,
          tileZoom: input.tileZoom,
          extent: kPatinaMvtExtent,
        ),
      );
      decodedTiles[(tileX: tile.tileX, tileY: tile.tileY)] = mercatorFeatures;
    } else {
      mercatorFeatures = tile.decoded!;
    }
    mercatorParts.add(mercatorFeatures);
  }

  final merged = ClassifiedTileFeatures.merge(mercatorParts);
  final projected = projectTileFeatures(merged, input.box);

  final scene = buildPatinaScene(
    cells: input.cells,
    features: projected,
    box: input.box,
    transform: input.transform,
    originals: input.originals,
    referenceHueDeg: input.referenceHueDeg,
    settledZoom: input.settledZoom,
    roadWidths: input.roadWidths,
  );

  return PatinaComposeOutput(scene: scene, decodedTiles: decodedTiles);
}
