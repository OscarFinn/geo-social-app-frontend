/// Solid-colour probe images and their source/layer wiring for
/// `../connector_probe_test.dart`, per `docs/connector-probe-spec.md`. Each
/// function registers one probe family's images and adds its layers above
/// whatever the style already has — `belowLayerId` is left null, which the
/// plugin places at the top of the current layer stack.
///
/// Composition mirrors `lib/features/map/ui/marker_frame_images.dart`:
/// registered images render at their composed logical size on both
/// platforms only when composed at the device pixel ratio, so every
/// `composeSolidColorImage` call here is scaled the same way the app's own
/// marker frames are.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:maplibre_gl/maplibre_gl.dart';

/// One anchor's ground coordinate plus its grid position, in a probe's own
/// column set — enough for a layer function to pick the right per-column
/// image without recomputing anything already decided when the anchor grid
/// was built.
typedef ProbeAnchor = ({double lat, double lng, int row, int col});

const kProbeRatioSource = 'probe-ratio-source';
const kProbeRatioSizeLayer = 'probe-ratio-size-layer';
const kProbeRatioOffsetLayer = 'probe-ratio-offset-layer';
const kProbeRatioYellowImage = 'probe-ratio-yellow';
const kProbeRatioBlueImage = 'probe-ratio-blue';
const kProbeRatioOrangeImage = 'probe-ratio-orange';
const kProbeRatioPurpleImage = 'probe-ratio-purple';

const kProbeTranslateSource = 'probe-translate-source';
const kProbeTranslateMagentaLayer = 'probe-translate-magenta-layer';
const kProbeTranslateCyanLayer = 'probe-translate-cyan-layer';
const kProbeTranslateMagentaImage = 'probe-translate-magenta';
const kProbeTranslateCyanImage = 'probe-translate-cyan';

const kProbeAnchorSource = 'probe-anchor-source';
const kProbeAnchorLayer = 'probe-anchor-layer';
const kProbeAnchorGreenImage = 'probe-anchor-green';
const kProbeAnchorSpringGreenImage = 'probe-anchor-spring-green';

/// Strip geometry for the `ratio` probe (`connector-probe-spec.md`, "Probe
/// ratio").
const double kRatioStripWidthPx = 120;
const double kRatioStripHeightPx = 10;
const double kRatioOffsetPx = 80;

/// Square geometry for the `translate` probe.
const double kTranslateSquarePx = 20;
const double kTranslateOffsetPx = 120;

/// Strip geometry for the `anchor` probe.
const double kAnchorStripWidthPx = 60;
const double kAnchorStripHeightPx = 40;

const _yellow = ui.Color(0xFFFFFF00);
const _blue = ui.Color(0xFF0080FF);
const _orange = ui.Color(0xFFFF8000);
const _purple = ui.Color(0xFFA000FF);
const _magenta = ui.Color(0xFFFF00FF);
const _cyan = ui.Color(0xFF00FFFF);
const _green = ui.Color(0xFF00FF00);
const _springGreen = ui.Color(0xFF00FF80);

/// A plain solid-colour rectangle, [color] filling [size] logical px,
/// encoded as a PNG at [scale] device px per logical px.
Future<Uint8List> composeSolidColorImage({
  required ui.Size size,
  required ui.Color color,
  double scale = 1.0,
}) async {
  final width = (size.width * scale).ceil();
  final height = (size.height * scale).ceil();
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  )..scale(scale);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, size.width, size.height),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

Map<String, dynamic> _featureCollection(
  List<ProbeAnchor> anchors,
  Map<String, dynamic> Function(ProbeAnchor anchor) properties,
) => {
  'type': 'FeatureCollection',
  'features': [
    for (final anchor in anchors)
      {
        'type': 'Feature',
        'geometry': {
          'type': 'Point',
          'coordinates': [anchor.lng, anchor.lat],
        },
        'properties': {
          'row': anchor.row,
          'col': anchor.col,
          ...properties(anchor),
        },
      },
  ],
};

/// Registers the `ratio` probe: a size strip (`iconAnchor: center`, no
/// offset) and an offset strip (`iconOffset` (0, -80)) at every grid anchor,
/// each strip coloured by its own column — left column yellow/orange, right
/// column blue/purple — so two strips from adjacent columns can never be
/// mistaken for one merged blob.
Future<void> addRatioProbeLayers(
  MapLibreMapController controller,
  List<ProbeAnchor> anchors, {
  required double imageScale,
}) async {
  const size = ui.Size(kRatioStripWidthPx, kRatioStripHeightPx);
  for (final entry in {
    kProbeRatioYellowImage: _yellow,
    kProbeRatioBlueImage: _blue,
    kProbeRatioOrangeImage: _orange,
    kProbeRatioPurpleImage: _purple,
  }.entries) {
    await controller.addImage(
      entry.key,
      await composeSolidColorImage(
        size: size,
        color: entry.value,
        scale: imageScale,
      ),
    );
  }

  await controller.addGeoJsonSource(
    kProbeRatioSource,
    _featureCollection(
      anchors,
      (anchor) => {
        'sizeImage': anchor.col == 0
            ? kProbeRatioYellowImage
            : kProbeRatioBlueImage,
        'offsetImage': anchor.col == 0
            ? kProbeRatioOrangeImage
            : kProbeRatioPurpleImage,
      },
    ),
  );

  await controller.addSymbolLayer(
    kProbeRatioSource,
    kProbeRatioSizeLayer,
    const SymbolLayerProperties(
      iconImage: [Expressions.get, 'sizeImage'],
      iconSize: 1,
      iconAnchor: 'center',
      iconRotationAlignment: 'viewport',
      iconPitchAlignment: 'viewport',
      iconAllowOverlap: true,
      iconIgnorePlacement: true,
    ),
    enableInteraction: false,
  );
  await controller.addSymbolLayer(
    kProbeRatioSource,
    kProbeRatioOffsetLayer,
    const SymbolLayerProperties(
      iconImage: [Expressions.get, 'offsetImage'],
      iconSize: 1,
      iconAnchor: 'center',
      iconOffset: [0, -kRatioOffsetPx],
      iconRotationAlignment: 'viewport',
      iconPitchAlignment: 'viewport',
      iconAllowOverlap: true,
      iconIgnorePlacement: true,
    ),
    enableInteraction: false,
  );
}

/// Registers the `translate` probe: a magenta square at every grid anchor,
/// and a cyan square on the same coordinate carried up by a
/// viewport-anchored `iconTranslate` of (0, -120). Colour doesn't encode
/// column here (every anchor gets the same magenta/cyan pair) — the grid
/// only widens the set of rows and columns a single pair's behaviour is
/// checked at.
Future<void> addTranslateProbeLayers(
  MapLibreMapController controller,
  List<ProbeAnchor> anchors, {
  required double imageScale,
}) async {
  const size = ui.Size(kTranslateSquarePx, kTranslateSquarePx);
  await controller.addImage(
    kProbeTranslateMagentaImage,
    await composeSolidColorImage(
      size: size,
      color: _magenta,
      scale: imageScale,
    ),
  );
  await controller.addImage(
    kProbeTranslateCyanImage,
    await composeSolidColorImage(size: size, color: _cyan, scale: imageScale),
  );

  await controller.addGeoJsonSource(
    kProbeTranslateSource,
    _featureCollection(anchors, (_) => const {}),
  );

  await controller.addSymbolLayer(
    kProbeTranslateSource,
    kProbeTranslateMagentaLayer,
    const SymbolLayerProperties(
      iconImage: kProbeTranslateMagentaImage,
      iconSize: 1,
      iconAnchor: 'center',
      iconRotationAlignment: 'viewport',
      iconPitchAlignment: 'viewport',
      iconAllowOverlap: true,
      iconIgnorePlacement: true,
    ),
    enableInteraction: false,
  );
  await controller.addSymbolLayer(
    kProbeTranslateSource,
    kProbeTranslateCyanLayer,
    const SymbolLayerProperties(
      iconImage: kProbeTranslateCyanImage,
      iconSize: 1,
      iconAnchor: 'center',
      iconTranslate: [0, -kTranslateOffsetPx],
      iconTranslateAnchor: 'viewport',
      iconRotationAlignment: 'viewport',
      iconPitchAlignment: 'viewport',
      iconAllowOverlap: true,
      iconIgnorePlacement: true,
    ),
    enableInteraction: false,
  );
}

/// Registers the `anchor` probe: a strip at every grid anchor, anchored at
/// its own bottom edge, coloured by column — left green, right spring
/// green — the same merge-proofing the `ratio` probe uses.
Future<void> addAnchorProbeLayers(
  MapLibreMapController controller,
  List<ProbeAnchor> anchors, {
  required double imageScale,
}) async {
  const size = ui.Size(kAnchorStripWidthPx, kAnchorStripHeightPx);
  await controller.addImage(
    kProbeAnchorGreenImage,
    await composeSolidColorImage(size: size, color: _green, scale: imageScale),
  );
  await controller.addImage(
    kProbeAnchorSpringGreenImage,
    await composeSolidColorImage(
      size: size,
      color: _springGreen,
      scale: imageScale,
    ),
  );

  await controller.addGeoJsonSource(
    kProbeAnchorSource,
    _featureCollection(
      anchors,
      (anchor) => {
        'iconImage': anchor.col == 0
            ? kProbeAnchorGreenImage
            : kProbeAnchorSpringGreenImage,
      },
    ),
  );

  await controller.addSymbolLayer(
    kProbeAnchorSource,
    kProbeAnchorLayer,
    const SymbolLayerProperties(
      iconImage: [Expressions.get, 'iconImage'],
      iconSize: 1,
      iconAnchor: 'bottom',
      iconRotationAlignment: 'viewport',
      iconPitchAlignment: 'viewport',
      iconAllowOverlap: true,
      iconIgnorePlacement: true,
    ),
    enableInteraction: false,
  );
}
