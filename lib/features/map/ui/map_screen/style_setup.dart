/// The map's source/layer/image stack, built once per style load.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:maplibre_gl/maplibre_gl.dart';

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
const kCandidacyQuadColor = ui.Color(0xFFFF3DF2);

/// How strongly the debug view quad's bands paint. Tunable.
const kViewQuadBandOpacity = 0.45;

/// Opacity of a card whose cluster fell outside the last settle's view quad.
/// Debug instrumentation for sizing the box cull's over-render — low enough
/// to read as rejected at a glance, high enough to still be legible when the
/// capture freeze brings it into view. Tunable.
const kOffscreenMarkerOpacity = 0.3;

/// Fades a card whose cluster the camera cannot see, per the `offscreen`
/// property every card feature carries.
///
/// Debug instrumentation, observable only under the capture freeze — an
/// off-screen marker is off screen. Set here as [kCardLayer]'s value before
/// any settle; `marker_group.dart`'s per-settle fade write multiplies this
/// back in whenever `kMapDebug` is on, since `setLayerProperties` nulls
/// every property it isn't given and that write already has to restate the
/// whole layer for the fade's own sake.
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

  // patina-migration: the hull/ring/ghost-hull/cluster-circle layer
  // declarations that used to live here are gone — cluster hulls and
  // circles now paint through the engine's native hull surface
  // (`hulls_binding.dart`'s `HullsBinding`, `setHulls`/`setHullStyles`),
  // not this maplibre GeoJSON pipeline.

  // The marker source is created here, ahead of kCardLayer further down,
  // purely so this dot layer — which must sit at this point in paint order,
  // below the connectors — has a source to reference; addGeoJsonSource
  // itself paints nothing, only the addLayer calls below fix paint order.
  await c.addGeoJsonSource(kMarkerSource, empty);
  await c.addCircleLayer(
    kMarkerSource,
    kMarkerDotLayer,
    CircleLayerProperties(
      circleRadius: kMapLayerStyle.groundDotRadiusPx,
      circleColor: markerColorHex(kMapLayerStyle.groundDotColor),
      circlePitchAlignment: 'map',
      circlePitchScale: 'map',
    ),
    filter: [
      '==',
      [Expressions.get, 'part'],
      'dot',
    ],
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

  // Above every cluster layer, so a card always wins the paint order over
  // the plain circle/hull it floats above. The source itself was already
  // created above, alongside kMarkerDotLayer. Every card — photo and
  // resolved text-only alike — is a plain raster bitmap in the renderer's
  // pooled preview-slot pool (`iconImage` names the slot; a still-loading
  // text card names the shared static skeleton image instead), so all of
  // them draw through this one property on this one layer and sort against
  // each other by screen depth (symbolZOrder) — a native SDF/text symbol
  // paints in its own GPU pass and could never be depth-compared against a
  // raster one. iconRotationAlignment/iconPitchAlignment are pinned to
  // viewport (rather than left at auto) so cards billboard toward the
  // camera at any bearing or pitch; iconSize 1 renders a bitmap at its own
  // pixel size — constant screen size across top-down zoom. iconAllowOverlap
  // is on: MapLibre's collision handling would otherwise silently drop
  // overlapping cards, hiding field density. No iconColor: every card
  // carries its own baked colour, and the layer holds no SDF image for a
  // tint to reach. The filter is what keeps this layer from also resolving
  // the dot features the same source carries.
  await c.addSymbolLayer(
    kMarkerSource,
    kCardLayer,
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
      // Under pitch, lower-on-screen (nearer) cards must paint over farther
      // ones; the default draw order ignores screen depth.
      symbolZOrder: 'viewport-y',
    ),
    filter: [
      '==',
      [Expressions.get, 'part'],
      'card',
    ],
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

  // Debug capture. Added last but anchored below the marker stratum, so it
  // sits over the basemap and the patina without covering a marker, and a
  // throw here cannot take an earlier layer's add with it.
  if (kMapDebug) {
    await c.addGeoJsonSource(kCaptureQuadSource, empty);
    await c.addFillLayer(
      kCaptureQuadSource,
      kCaptureQuadLayer,
      FillLayerProperties(
        fillColor: markerColorHex(kCaptureQuadColor),
        fillOpacity: kCaptureQuadFillOpacity,
      ),
      belowLayerId: kMarkerDotLayer,
      enableInteraction: false,
    );
    await c.addLineLayer(
      kCaptureQuadSource,
      kCaptureQuadOutlineLayer,
      LineLayerProperties(
        lineColor: markerColorHex(kCaptureQuadColor),
        lineWidth: kCaptureQuadOutlineWidthPx,
      ),
      belowLayerId: kMarkerDotLayer,
      enableInteraction: false,
    );

    // Bands sit below the connector and card layers, so a band reads
    // against the markers standing on it rather than over them.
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

    await c.addGeoJsonSource(kCandidacyQuadSource, empty);
    await c.addLineLayer(
      kCandidacyQuadSource,
      kCandidacyQuadOutlineLayer,
      LineLayerProperties(
        lineColor: markerColorHex(kCandidacyQuadColor),
        lineWidth: kCaptureQuadOutlineWidthPx,
      ),
      belowLayerId: kConnectorLayer,
      enableInteraction: false,
    );
  }
}
