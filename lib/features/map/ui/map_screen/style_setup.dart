/// The map's source/layer/image stack, built once per style load.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/map_render/feature_builders.dart'
    show hlInList, hlPrimary;
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';
import '../../map_debug.dart';
import '../map_layer_style.dart';
import '../marker/marker_frame_images.dart' show MarkerFrameImage;
import '../marker/marker_style.dart';

/// The debug capture's frozen view shape. Fill kept faint — the shape is
/// read against the markers standing on it, so it must not wash them out.
/// Tunable.
const kCaptureQuadColor = ui.Color(0xFF00E5FF);
const kCaptureQuadFillOpacity = 0.12;
const kCaptureQuadOutlineWidthPx = 2.0;

/// How strongly the debug view quad's bands paint. Tunable.
const kViewQuadBandOpacity = 0.45;

/// Opacity of a card whose cluster fell outside the last settle's view quad.
/// Debug instrumentation for sizing the box cull's over-render — low enough
/// to read as rejected at a glance, high enough to still be legible when the
/// capture freeze brings it into view. Tunable.
const kOffscreenMarkerOpacity = 0.3;

/// The `hl` highlight ramp as a layer-property expression. Shared by the
/// hull outline and the hull-less fallback circle so a highlight reads the
/// same however a cell happens to be drawn.
List<dynamic> highlightColorMatch() => [
  Expressions.match,
  [Expressions.get, 'hl'],
  hlPrimary,
  markerColorHex(kMapLayerStyle.clusterPrimaryColor),
  hlInList,
  markerColorHex(kMapLayerStyle.clusterInListColor),
  markerColorHex(kMapLayerStyle.clusterDefaultColor),
];

/// Crisp at the outermost band, blurred at the innermost, over whichever
/// property carries this feature's position in its cell's band run.
List<dynamic> ringBlurExpression(String fracProperty) => [
  Expressions.interpolate,
  ['linear'],
  [Expressions.get, fracProperty],
  0,
  0,
  1,
  kMapLayerStyle.clusterHullRingMaxBlurPx,
];

/// Fades a card whose cluster the camera cannot see, per the `offscreen`
/// property every card feature carries.
///
/// Debug instrumentation, and only observable under the capture freeze —
/// an off-screen marker is off screen. Set once at layer creation rather
/// than written per settle: `setLayerProperties` nulls every property it
/// isn't given, so a runtime opacity write would have to restate the whole
/// layer.
const List<dynamic> offscreenOpacityExpression = [
  'case',
  [Expressions.get, 'offscreen'],
  kOffscreenMarkerOpacity,
  1.0,
];

/// Registers every marker/connector image and adds every source and layer
/// the map draws on, in paint order. Called once per style load (including
/// a style reload), so it must not assume any prior state survived.
Future<void> setUpMapStyle(
  MapLibreMapController c, {
  required List<MarkerFrameImage> frameImages,
  // Structurally the frame-image record, but deliberately not the
  // MarkerFrameImage typedef: connector pieces aren't marker frames, the two
  // sets just register through the same call.
  required List<({String name, Uint8List bytes, bool sdf})> connectorImages,
  required SymbolLayerProperties connectorLayer,
  required SymbolLayerProperties connectorPointerLayer,
}) async {
  // Registration only — no layer references these yet, so this is a
  // no-op on what's actually drawn.
  for (final image in frameImages) {
    await c.addImage(image.name, image.bytes, image.sdf);
  }
  // The connector's shared library: a corner per turn radius, the pointer,
  // and a strip per length bucket — registered once here rather than
  // composed per marker per settle.
  for (final image in connectorImages) {
    await c.addImage(image.name, image.bytes, image.sdf);
  }

  const empty = <String, dynamic>{
    'type': 'FeatureCollection',
    'features': <Map<String, dynamic>>[],
  };

  await c.addGeoJsonSource(kFarSource, empty);
  // Invisible by design, not dead: this is (a) the far-cell tap target
  // (interaction stays on, radius kept at a real tap-target size) and
  // (b) the belowLayerId anchor every patina shard layer slots under —
  // the patina shards are the far-cell visual.
  await c.addCircleLayer(
    kFarSource,
    kFarLayer,
    const CircleLayerProperties(
      circleRadius: 16,
      circleOpacity: 0,
      circleStrokeWidth: 0,
    ),
  );

  await c.addGeoJsonSource(kGhostClusterHullSource, empty);
  // Style paint order follows call order, so adding both ghost layers
  // before both live ones keeps the whole ghost stratum underneath. The
  // fill is interactive (a tap transfers the drill root); the outline is
  // flat neutral, since ghosts carry no `hl` to match a highlight on.
  await c.addFillLayer(
    kGhostClusterHullSource,
    kGhostClusterHullLayer,
    FillLayerProperties(
      fillColor: markerColorHex(kMapLayerStyle.ghostHullFillColor),
      fillOpacity: kMapLayerStyle.ghostHullFillOpacity,
    ),
  );
  await c.addLineLayer(
    kGhostClusterHullSource,
    kGhostClusterHullOutlineLayer,
    LineLayerProperties(
      lineColor: markerColorHex(kMapLayerStyle.ghostHullOutlineColor),
      lineWidth: kMapLayerStyle.ghostHullOutlineWidthPx,
    ),
    enableInteraction: false,
  );

  await c.addGeoJsonSource(kGhostClustersSource, empty);
  // The scoped-out context a drill leaves visible, painting under the live
  // clusters layer. Interactive — a tap transfers the drill root — but the
  // plugin resolves a tap to the single topmost interactive layer, so an
  // overlapping tap reaches the live layer only.
  await c.addCircleLayer(
    kGhostClustersSource,
    kGhostClustersLayer,
    CircleLayerProperties(
      circleRadius: clusterRadiusExpression(),
      circleColor: markerColorHex(kMapLayerStyle.ghostCircleColor),
      circleOpacity: kMapLayerStyle.ghostCircleOpacity,
      circlePitchAlignment: 'map',
      circlePitchScale: 'map',
    ),
    // Fallback-only: a hulled ghost cell's tap target is its hull fill,
    // not this circle (mirrors kClustersLayer's own filter below).
    filter: [
      '!',
      ['get', 'hulled'],
    ],
  );

  await c.addGeoJsonSource(kClusterHullSource, empty);
  // Added before kClustersLayer so both hull layers paint below it, with
  // each marker on top of its own hull fill.
  // The source carries the cell's own ring plus a shrunk copy per count
  // band, so the fill and outline take only the unbanded one — a fill per
  // ring would stack its own opacity on the same footprint.
  const cellOnly = [
    '!',
    ['has', 'ring'],
  ];
  // Invisible on purpose, not dead: the ring fills own the hull's look but
  // are non-interactive, so this transparent fill is the only thing a tap on
  // a hulled cell can resolve against — remove it and hulled cells stop
  // drilling.
  await c.addFillLayer(
    kClusterHullSource,
    kClusterHullLayer,
    const FillLayerProperties(fillColor: '#000000', fillOpacity: 0.0),
    filter: cellOnly,
  );

  // A hard outline over the translucent fill, coloured like the circle so
  // the in-list/primary highlight survives on hulled cells.
  await c.addLineLayer(
    kClusterHullSource,
    kClusterHullOutlineLayer,
    LineLayerProperties(
      lineWidth: kMapLayerStyle.clusterHullOutlineWidthPx,
      lineColor: [Expressions.get, 'ringColor'],
      lineOpacity: kMapLayerStyle.clusterHullOutlineOpacity,
    ),
    filter: cellOnly,
    enableInteraction: false,
  );

  // The inner rings, one per power of ten the cell's count reaches. Their
  // inset is baked into the geometry, so this layer only paints.
  await c.addLineLayer(
    kClusterHullSource,
    kClusterHullRingOutlineLayer,
    LineLayerProperties(
      lineWidth: kMapLayerStyle.clusterHullRingWidthPx,
      lineColor: ['get', 'ringColor'],
      lineOpacity: kMapLayerStyle.clusterHullRingOpacity,
    ),
    filter: ['has', 'ring'],
    enableInteraction: false,
  );
  await c.addFillLayer(
    kClusterHullSource,
    kClusterHullRingLayer,
    FillLayerProperties(
      fillColor: ['get', 'ringColor'],
      fillOpacity: [
        Expressions.interpolate,
        ['linear'],
        [Expressions.get, 'ring_frac'],
        0,
        kMapLayerStyle.clusterHullFillOpacity,
        1,
        0.04,
      ],
    ),
    filter: ['has', 'ring'],
    enableInteraction: false,
  );

  await c.addGeoJsonSource(kClustersSource, empty);
  // Smooth GPU circles laid flat on the map plane (pitch-alignment: map),
  // so they foreshorten with tilt instead of billboarding at the camera.
  await c.addCircleLayer(
    kClustersSource,
    kClustersLayer,
    CircleLayerProperties(
      circleRadius: clusterRadiusExpression(),
      circleColor: markerColorHex(kMapLayerStyle.clusterHullFillColor),
      circlePitchAlignment: 'map',
      circlePitchScale: 'map',
      circleStrokeWidth: kMapLayerStyle.clusterHullOutlineWidthPx,
      circleStrokeColor: highlightColorMatch(),
      circleOpacity: kMapLayerStyle.clusterHullFillOpacity,
    ),
    // Fallback-only: a hulled cell's tap target and paint are its hull
    // fill (kClusterHullLayer), not this circle.
    filter: [
      '!',
      ['get', 'hulled'],
    ],
  );

  // The hull's rings as circles. Each band's scale rides on the feature,
  // so a layer only multiplies the base radius by it; a band the cell
  // never reached has no property, which is the filter.
  for (
    var band = 1;
    band <= kMapLayerStyle.clusterHullRingCircleBands;
    band++
  ) {
    await c.addCircleLayer(
      kClustersSource,
      clusterCircleRingLayer(band),
      CircleLayerProperties(
        circleRadius: clusterRingRadiusExpression('ringScale$band'),
        circleOpacity: 0,
        circleStrokeWidth: kMapLayerStyle.clusterHullRingWidthPx,
        circleStrokeColor: [Expressions.get, 'ringColor\$band'],
        circleStrokeOpacity: kMapLayerStyle.clusterHullRingOpacity,
        circleBlur: ringBlurExpression('ringFrac$band'),
        circlePitchAlignment: 'map',
        circlePitchScale: 'map',
      ),
      filter: ['has', 'ringScale$band'],
      enableInteraction: false,
    );
  }

  await c.addSymbolLayer(
    kClustersSource,
    'clusters-count-layer',
    SymbolLayerProperties(
      textField: [Expressions.get, 'count'],
      textSize: kMapLayerStyle.clusterLabelSizePx,
      textColor: markerColorHex(kMapLayerStyle.clusterLabelColor),
      textIgnorePlacement: true,
      textAllowOverlap: true,
    ),
    filter: ['has', 'count'],
    enableInteraction: false,
  );
  await c.addSymbolLayer(
    kClustersSource,
    'clusters-type-layer',
    SymbolLayerProperties(
      textField: [
        Expressions.match,
        [Expressions.get, 'postType'],
        'text_only',
        'T',
        'camera',
        'C',
        'album',
        'A',
        '',
      ],
      textSize: kMapLayerStyle.clusterLabelSizePx,
      textColor: markerColorHex(kMapLayerStyle.clusterLabelColor),
      textIgnorePlacement: true,
      textAllowOverlap: true,
    ),
    filter: [
      '!',
      ['has', 'count'],
    ],
    enableInteraction: false,
  );

  await c.addGeoJsonSource(kDotSource, empty);
  await c.addCircleLayer(
    kDotSource,
    kDotLayer,
    CircleLayerProperties(
      circleRadius: kMapLayerStyle.groundDotRadiusPx,
      circleColor: markerColorHex(kMapLayerStyle.groundDotColor),
      circlePitchAlignment: 'map',
      circlePitchScale: 'map',
    ),
    enableInteraction: false,
  );

  await c.addGeoJsonSource(kConnectorSource, empty);
  // Connector pieces, added below the card layers so a connector always
  // passes behind the marker it belongs to. Each feature is anchored at
  // its seed and placed by its own iconOffset; symbolSortKey is the
  // marker's screen depth and is shared across its pieces, so a whole
  // connector sorts as one unit rather than fragmenting against another
  // marker's. symbolZOrder is left at its default, which defers to the
  // sort key when one is present.
  await c.addSymbolLayer(
    kConnectorSource,
    kConnectorLayer,
    connectorLayer,
    filter: [
      '!=',
      [Expressions.get, 'piece'],
      'pointer',
    ],
    enableInteraction: false,
  );

  // The pointer sits on its own layer so it can carry the card's float as an
  // unscaled screen-space translate, exactly as the card layers do, while
  // the pieces below keep their own coordinates and no translate at all.
  // One source feeds both, split by the feature's own `piece` property.
  await c.addSymbolLayer(
    kConnectorSource,
    kConnectorPointerLayer,
    connectorPointerLayer,
    filter: [
      '==',
      [Expressions.get, 'piece'],
      'pointer',
    ],
    enableInteraction: false,
  );

  await c.addGeoJsonSource(kPreviewSource, empty);
  // Above every cluster layer, so the composed bitmap always wins the
  // paint order over the plain circle/hull it floats above.
  // iconRotationAlignment/iconPitchAlignment are pinned to viewport
  // (rather than left at auto) so previews billboard toward the camera
  // at any bearing or pitch; iconSize 1 renders the bitmap at its own
  // pixel size — constant screen size across top-down zoom.
  // iconAllowOverlap is on: MapLibre's collision handling would
  // otherwise silently drop overlapping previews, hiding field density.
  await c.addSymbolLayer(
    kPreviewSource,
    kPreviewLayer,
    SymbolLayerProperties(
      iconImage: [Expressions.get, 'iconImage'],
      iconSize: 1,
      iconAnchor: 'bottom',
      // Floats the card off its ground point, leaving room for the
      // connector to run between them. A translate rather than an offset:
      // translate lands in screen space after projection, where an offset is
      // applied before it and so is stretched under pitch — which would move
      // the frame off the distance above its ground point that the
      // connector geometry is solved against. Padding the image instead
      // would cost resident memory for the session.
      iconTranslate: [0, -kMarkerStyle.cardFloatPx],
      iconTranslateAnchor: 'viewport',
      iconRotationAlignment: 'viewport',
      iconPitchAlignment: 'viewport',
      iconAllowOverlap: true,
      iconOpacity: kMapDebug ? offscreenOpacityExpression : null,
      // Under pitch, lower-on-screen (nearer) previews must paint over
      // farther ones; the default draw order ignores screen depth.
      symbolZOrder: 'viewport-y',
    ),
  );

  await c.addGeoJsonSource(kTextMarkerSource, empty);
  // Text-only clusters render as a native symbol rather than a composed
  // bitmap: iconImage and textField are both feature properties on this
  // one layer (loading vs. resolved swaps the frame and supplies the
  // body), matching kPreviewLayer's own iconAllowOverlap/rotation/pitch/
  // zOrder conventions. iconAnchor bottom matches kPreviewLayer too.
  // Every size, colour and offset here comes from kMarkerStyle, which the
  // frame images and the line breaking are built from as well — the text
  // must render at the size it was broken at, and the frame must be the
  // width the wrap was measured against.
  // iconColor is set because the frame is a plain SDF image (alpha-only,
  // no colour of its own) and SDF's own default tint is black, not the
  // white the frame is designed to read as.
  await c.addSymbolLayer(
    kTextMarkerSource,
    kTextMarkerLayer,
    SymbolLayerProperties(
      iconImage: [Expressions.get, 'iconImage'],
      iconSize: 1,
      iconAnchor: 'bottom',
      // Screen-space, matching kPreviewLayer — and applied to the text as
      // well, so the body rides with the frame it sits in rather than
      // staying behind at the ground point.
      iconTranslate: [0, -kMarkerStyle.cardFloatPx],
      iconTranslateAnchor: 'viewport',
      textTranslate: [0, -kMarkerStyle.cardFloatPx],
      textTranslateAnchor: 'viewport',
      iconColor: markerColorHex(kMarkerStyle.frameColor),
      iconRotationAlignment: 'viewport',
      iconPitchAlignment: 'viewport',
      iconAllowOverlap: true,
      textField: [Expressions.get, 'text'],
      textSize: kMarkerStyle.textFontSizePx,
      textColor: markerColorHex(kMarkerStyle.textColor),
      textMaxWidth: kMarkerStyle.textMaxWidthEms,
      textLineHeight: kMarkerStyle.textLineHeightMultiple,
      textAnchor: 'left',
      textJustify: 'left',
      textOffset: [
        kMarkerStyle.textOffsetEms.dx,
        kMarkerStyle.textOffsetEms.dy,
      ],
      textRotationAlignment: 'viewport',
      textPitchAlignment: 'viewport',
      textAllowOverlap: true,
      iconOpacity: kMapDebug ? offscreenOpacityExpression : null,
      textOpacity: kMapDebug ? offscreenOpacityExpression : null,
      symbolZOrder: 'viewport-y',
    ),
  );

  await c.addGeoJsonSource(kPinRadiusSource, empty);
  await c.addCircleLayer(
    kPinRadiusSource,
    kPinRadiusLayer,
    CircleLayerProperties(
      circleRadius: pinRadiusExpression(),
      circleColor: markerColorHex(kMapLayerStyle.pinRadiusColor),
      circleOpacity: kMapLayerStyle.pinRadiusFillOpacity,
      circleStrokeWidth: kMapLayerStyle.pinRadiusStrokeWidthPx,
      circleStrokeColor: markerColorHex(kMapLayerStyle.pinRadiusColor),
      circleStrokeOpacity: kMapLayerStyle.pinRadiusStrokeOpacity,
    ),
    enableInteraction: false,
  );

  await c.addGeoJsonSource(kPinSource, empty);
  await c.addCircleLayer(
    kPinSource,
    kPinLayer,
    CircleLayerProperties(
      circleRadius: kMapLayerStyle.pinDotRadiusPx,
      circleColor: markerColorHex(kMapLayerStyle.pinColor),
    ),
    enableInteraction: false,
  );

  // Debug capture. Added last but anchored below the ghost stratum, so
  // it sits over the basemap and the patina without covering any cluster
  // layer, and a throw here cannot take an earlier layer's add with it.
  if (kMapDebug) {
    await c.addGeoJsonSource(kCaptureQuadSource, empty);
    await c.addFillLayer(
      kCaptureQuadSource,
      kCaptureQuadLayer,
      FillLayerProperties(
        fillColor: markerColorHex(kCaptureQuadColor),
        fillOpacity: kCaptureQuadFillOpacity,
      ),
      belowLayerId: kGhostClusterHullLayer,
      enableInteraction: false,
    );
    await c.addLineLayer(
      kCaptureQuadSource,
      kCaptureQuadOutlineLayer,
      LineLayerProperties(
        lineColor: markerColorHex(kCaptureQuadColor),
        lineWidth: kCaptureQuadOutlineWidthPx,
      ),
      belowLayerId: kGhostClusterHullLayer,
      enableInteraction: false,
    );

    // Bands sit above every cluster layer but below the connector and
    // card layers, so a band reads against the markers standing on it
    // rather than over them.
    await c.addGeoJsonSource(kViewQuadBandSource, empty);
    await c.addFillLayer(
      kViewQuadBandSource,
      kViewQuadBandLayer,
      FillLayerProperties(
        fillColor: [Expressions.get, 'bandColor'],
        fillOpacity: kViewQuadBandOpacity,
      ),
      belowLayerId: kConnectorLayer,
      enableInteraction: false,
    );
  }
}
