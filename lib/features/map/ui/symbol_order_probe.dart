/// Debug rig testing whether MapLibre's `symbolZOrder: 'viewport-y'` breaks
/// ties between symbols at an identical anchor point by source feature
/// order, and whether that tie-break holds stable across a source rewrite.
/// Gated on [kMapDebug] everywhere it's wired in; nothing here is reachable
/// from a normal build.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/map_render/map_sources.dart'
    show kOrderProbeUnderImage, kOrderProbeOverImage;

const _kOrderProbeGridSize = 8;
const _kOrderProbeSpacingDeg = 0.005;

/// Composes a solid [widthPx] x [heightPx] rectangle PNG in [color] — the
/// probe's whole visual is "is this shape on top", so no gradient or frame
/// is needed.
Future<Uint8List> composeOrderProbeRect({
  required int widthPx,
  required int heightPx,
  required ui.Color color,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, widthPx.toDouble(), heightPx.toDouble()),
  );
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, widthPx.toDouble(), heightPx.toDouble()),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(widthPx, heightPx);
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// One registerable probe image: the `addImage` name paired with its bytes.
typedef OrderProbeImage = ({String name, Uint8List bytes});

/// The probe pair: "under" is a 48x48 square, "over" is a 12x72 bar, both
/// bottom-anchored at the same point so the bar's top 24px always clears the
/// square. Read the result as: bar crossing the square means the later
/// emitted symbol painted on top; only the stub above the square means the
/// earlier one did; no blue at all means the rig itself is broken.
Future<List<OrderProbeImage>> composeOrderProbeImages() async {
  final results = await Future.wait([
    composeOrderProbeRect(
      widthPx: 48,
      heightPx: 48,
      color: const ui.Color(0xFFFF8C00),
    ),
    composeOrderProbeRect(
      widthPx: 12,
      heightPx: 72,
      color: const ui.Color(0xFF1565C0),
    ),
  ]);
  return [
    (name: kOrderProbeUnderImage, bytes: results[0]),
    (name: kOrderProbeOverImage, bytes: results[1]),
  ];
}

Map<String, dynamic> _orderProbeFeature({
  required String id,
  required double lat,
  required double lng,
  required String iconImage,
}) => {
  'type': 'Feature',
  'id': id,
  'geometry': {
    'type': 'Point',
    'coordinates': [lng, lat],
  },
  'properties': {'iconImage': iconImage},
};

/// An [_kOrderProbeGridSize] x [_kOrderProbeGridSize] grid of co-anchored
/// pairs centred on ([centerLat], [centerLng]), spaced [_kOrderProbeSpacingDeg]
/// degrees apart.
///
/// Each pair's two features share one coordinate exactly, with "over"
/// emitted before "under". Emission order is this experiment's control
/// knob: observed device behaviour is that the earlier-emitted symbol
/// settles on top, so `symbolZOrder: 'viewport-y'`'s tie-break behaviour is
/// read off which square ends up on top across the grid.
List<Map<String, dynamic>> orderProbeFeatures({
  required double centerLat,
  required double centerLng,
}) {
  const offset = (_kOrderProbeGridSize - 1) / 2;
  final features = <Map<String, dynamic>>[];
  var n = 0;
  for (var row = 0; row < _kOrderProbeGridSize; row++) {
    for (var col = 0; col < _kOrderProbeGridSize; col++) {
      final lat = centerLat + (row - offset) * _kOrderProbeSpacingDeg;
      final lng = centerLng + (col - offset) * _kOrderProbeSpacingDeg;
      features.add(
        _orderProbeFeature(
          id: 'probe-$n-over',
          lat: lat,
          lng: lng,
          iconImage: kOrderProbeOverImage,
        ),
      );
      features.add(
        _orderProbeFeature(
          id: 'probe-$n-under',
          lat: lat,
          lng: lng,
          iconImage: kOrderProbeUnderImage,
        ),
      );
      n++;
    }
  }
  return features;
}
