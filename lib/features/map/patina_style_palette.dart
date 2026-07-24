/// Runtime loader for the live MapTiler style's own paint colours — the
/// "Originals load from the live style" contract in
/// `docs/patina-far-cells-plan.md`. [kDefaultBaseColors] stays the shipped
/// offline fallback; this file replaces it with whatever the style actually
/// renders, so restyling the basemap re-themes patina with zero code
/// changes.
library;

import 'dart:convert';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/patina_render/patina_style_width_rewrite.dart'
    show kPatinaWidthLayerIds;
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';

/// The MapTiler style id both the native map (`ui/map_screen.dart`) and this
/// loader read from — one id shared between the two so a restyle can't drift
/// them apart.
const String kPatinaStyleId = '019f8b5a-62ec-70a8-b6f4-894ab9108247';

/// Builds the MapTiler `style.json` URL for [kPatinaStyleId] — the exact
/// style the native map itself loads.
String patinaStyleUrl({required String apiKey}) =>
    'https://api.maptiler.com/maps/$kPatinaStyleId/style.json?key=$apiKey';

/// Style layer id -> the class key(s) ([kBaseColorClasses]) it supplies a
/// colour for. One-to-many only for the road network, whose seven classes
/// all fan out from the style's single `Road network` layer colour.
const Map<String, List<String>> _kLayerIdToClasses = {
  'Background': ['background'],
  'Grass': ['grass'],
  'Wood': ['wood'],
  'Cemetery': ['cemetery'],
  'Water': ['water'],
  'River': ['river'],
  'Bridge': ['bridge'],
  'Pier': ['pier'],
  'Path minor': ['path_pedestrian'],
  'Path': ['path'],
  'Road network': [
    'motorway',
    'trunk',
    'primary',
    'secondary',
    'tertiary',
    'minor',
    'service',
  ],
  'Railway': ['rail'],
  'Building': ['building'],
};

/// Parses [styleJson]'s `layers` into every [kBaseColorClasses] key's own
/// settled paint colour. Never throws: a layer missing from the style, a
/// paint colour this can't parse, or a class the style never mentions all
/// fall back to [kDefaultBaseColors]'s own entry for that class.
Map<String, ui.Color> parseStylePalette(Map<String, dynamic> styleJson) {
  final found = <String, ui.Color>{};
  final layers = styleJson['layers'];
  if (layers is List) {
    for (final layer in layers) {
      if (layer is! Map) continue;
      final classes = _kLayerIdToClasses[layer['id']];
      if (classes == null) continue;
      final color = _paintColor(layer['paint']);
      if (color == null) continue;
      for (final cls in classes) {
        found[cls] = color;
      }
    }
  }
  return {
    for (final cls in kBaseColorClasses)
      cls: found[cls] ?? kDefaultBaseColors[cls]!,
  };
}

/// Parses [styleJson]'s `layers` into every [kPatinaWidthLayerIds] entry's
/// own raw `line-width` paint value — a MapLibre expression (`List`) or a
/// legacy `{stops: [...], base: ...}` function (`Map`), untouched, for
/// `patina_layer_style.dart`'s road-width rewrite to interpret. A layer
/// missing from the style, or missing a `line-width` of its own, is simply
/// absent from the result — the rewrite's own fallback handles that the
/// same as an untranslatable field.
Map<String, Object> parseStyleLineWidths(Map<String, dynamic> styleJson) {
  final found = <String, Object>{};
  final layers = styleJson['layers'];
  if (layers is List) {
    for (final layer in layers) {
      if (layer is! Map) continue;
      final id = layer['id'];
      if (id is! String || !kPatinaWidthLayerIds.contains(id)) continue;
      final width = (layer['paint'] as Map?)?['line-width'];
      if (width == null) continue;
      found[id] = width as Object;
    }
  }
  return found;
}

ui.Color? _paintColor(dynamic paint) {
  if (paint is! Map) return null;
  final raw =
      paint['fill-color'] ?? paint['line-color'] ?? paint['background-color'];
  return _colorValue(raw);
}

/// Resolves one paint colour value in whichever of the three shapes MapTiler
/// styles use: a plain colour string, an `['interpolate', ...]` expression
/// (last stop is the settled, fully-opaque end), or a legacy
/// `{'stops': [[zoom, colour], ...]}` object (same last-stop rule) —
/// recursing on the last element covers both without telling them apart.
ui.Color? _colorValue(dynamic raw) {
  if (raw is String) return _colorString(raw);
  if (raw is List) return raw.isEmpty ? null : _colorValue(raw.last);
  if (raw is Map) {
    final stops = raw['stops'];
    if (stops is! List || stops.isEmpty) return null;
    final lastStop = stops.last;
    if (lastStop is! List || lastStop.length < 2) return null;
    return _colorValue(lastStop[1]);
  }
  return null;
}

ui.Color? _colorString(String raw) {
  final s = raw.trim();
  if (s.startsWith('#')) return _hex(s);
  if (s.startsWith('hsl')) return _hsl(s); // matches hsl(...) and hsla(...)
  return null;
}

ui.Color? _hex(String s) {
  final digits = s.substring(1);
  if (digits.length != 6) return null;
  final value = int.tryParse(digits, radix: 16);
  return value == null ? null : ui.Color(0xFF000000 | value);
}

/// `hsl(h,s%,l%)` / `hsla(h,s%,l%,a)` — alpha, when present, is ignored:
/// patina wants the settled *colour*, not the layer's own opacity.
ui.Color? _hsl(String s) {
  final open = s.indexOf('(');
  final close = s.indexOf(')');
  if (open == -1 || close == -1 || close < open) return null;
  final parts = s
      .substring(open + 1, close)
      .split(',')
      .map((p) => p.trim())
      .toList();
  if (parts.length < 3) return null;
  final h = double.tryParse(parts[0]);
  final s100 = double.tryParse(parts[1].replaceAll('%', ''));
  final l100 = double.tryParse(parts[2].replaceAll('%', ''));
  if (h == null || s100 == null || l100 == null) return null;
  return _hslToColor(h: h, s: s100 / 100, l: l100 / 100);
}

/// Standard HSL -> sRGB conversion (the C/X/m formula).
ui.Color _hslToColor({
  required double h,
  required double s,
  required double l,
}) {
  final hue = h % 360;
  final c = (1 - (2 * l - 1).abs()) * s;
  final x = c * (1 - ((hue / 60) % 2 - 1).abs());
  final m = l - c / 2;
  double r1, g1, b1;
  if (hue < 60) {
    r1 = c;
    g1 = x;
    b1 = 0;
  } else if (hue < 120) {
    r1 = x;
    g1 = c;
    b1 = 0;
  } else if (hue < 180) {
    r1 = 0;
    g1 = c;
    b1 = x;
  } else if (hue < 240) {
    r1 = 0;
    g1 = x;
    b1 = c;
  } else if (hue < 300) {
    r1 = x;
    g1 = 0;
    b1 = c;
  } else {
    r1 = c;
    g1 = 0;
    b1 = x;
  }
  return ui.Color.fromARGB(
    255,
    ((r1 + m) * 255).round().clamp(0, 255),
    ((g1 + m) * 255).round().clamp(0, 255),
    ((b1 + m) * 255).round().clamp(0, 255),
  );
}

/// Fetches [styleUrl]'s style JSON and parses it via [parseStylePalette].
/// Never throws: any failure (network, decode, or parse) logs and returns
/// [kDefaultBaseColors] instead, so a flaky fetch degrades to the shipped
/// offline palette rather than blocking the caller.
Future<Map<String, ui.Color>> fetchStylePalette({
  required Dio dio,
  required String styleUrl,
}) async {
  try {
    final response = await dio.get<String>(
      styleUrl,
      options: Options(responseType: ResponseType.plain),
    );
    final decoded = jsonDecode(response.data!) as Map<String, dynamic>;
    return parseStylePalette(decoded);
  } catch (e) {
    debugPrint('[PATINA] style palette fallback: $e');
    return Map.of(kDefaultBaseColors);
  }
}

/// The live style's own decoded JSON, fetched once per session — the one
/// GET [patinaStylePaletteProvider] and [patinaStyleLineWidthsProvider]
/// both parse their own slice from, rather than each fetching it
/// separately. `null` on any fetch/decode failure; each reader below
/// resolves its own fallback rather than surfacing an error state.
final _patinaStyleJsonProvider = FutureProvider<Map<String, dynamic>?>((
  ref,
) async {
  final apiKey = dotenv.env['MAPTILER_API_KEY']!;
  try {
    final response = await Dio().get<String>(
      patinaStyleUrl(apiKey: apiKey),
      options: Options(responseType: ResponseType.plain),
    );
    return jsonDecode(response.data!) as Map<String, dynamic>;
  } catch (e) {
    debugPrint('[PATINA] style fetch failed: $e');
    return null;
  }
}, name: 'patinaStyleJson');

/// The live style's palette, resolved once per session from
/// [_patinaStyleJsonProvider]'s shared fetch. `patina_overlay_provider.dart`
/// and `patina_vector_overlay_provider.dart` both watch this and use
/// [kDefaultBaseColors] while it's loading or if the fetch failed,
/// recomposing once it lands.
final patinaStylePaletteProvider = FutureProvider<Map<String, ui.Color>>((
  ref,
) async {
  final styleJson = await ref.watch(_patinaStyleJsonProvider.future);
  return styleJson == null
      ? Map.of(kDefaultBaseColors)
      : parseStylePalette(styleJson);
}, name: 'patinaStylePalette');

/// Every [kPatinaWidthLayerIds] layer's own raw `line-width` JSON, resolved
/// once per session from the same [_patinaStyleJsonProvider] fetch
/// [patinaStylePaletteProvider] shares. Empty while loading or on fetch
/// failure — `patina_layer_style.dart`'s road-width rewrite already treats
/// a missing layer as its own fallback case, so there's nothing extra to
/// special-case here. `patina_vector_overlay_provider.dart` is the sole
/// consumer (the bitmap pipeline keeps its own ground-true derivation).
final patinaStyleLineWidthsProvider = FutureProvider<Map<String, Object>>((
  ref,
) async {
  final styleJson = await ref.watch(_patinaStyleJsonProvider.future);
  return styleJson == null ? const {} : parseStyleLineWidths(styleJson);
}, name: 'patinaStyleLineWidths');
