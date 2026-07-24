/// Evaluates a live MapTiler style layer's own `line-width` paint value —
/// the width the vector patina pipeline bakes a road/waterway line to
/// (`docs/patina-vector-plan.md`, "Road widths"). MapLibre's style spec
/// allows `["zoom"]` only as the input of one outermost `interpolate`/`step`
/// expression per property; a style width naturally nests a per-class
/// `match` inside a zoom curve, so reproducing it as one legal expression
/// means evaluating the style's own curve at chosen zooms rather than
/// wrapping/substituting it wholesale. [evaluateStyleWidthExpression] is
/// that evaluator: given a zoom and the feature's own `class` string, it
/// walks `interpolate`/`step`/`match`/legacy-stops nodes and a numeric
/// literal down to one width. `patina_layer_style.dart`'s
/// `roadLineWidthExpression`/`waterwayLinePaint` are the sole callers —
/// they bake the union of every contributing layer's own stop zooms into
/// one `["interpolate", ["linear"], ["zoom"], ...]` whose per-stop outputs
/// this evaluator computes, then run [assertCameraExpressionLegal] on the
/// result. Pure Dart, no Flutter/Riverpod import — same isolate-safety
/// invariant as the rest of this directory.
library;

import 'dart:math' as math;

/// Style layer id -> the class(es) whose width `patina_layer_style.dart`'s
/// outer per-class dispatch routes to that layer's own evaluated curve.
/// Mirrors `features/map/patina_style_palette.dart`'s own layer->class
/// fan-out (`_kLayerIdToClasses`) restricted to the line layers that carry
/// a road/waterway width — kept as this engine's own constant rather than
/// imported, since `features/map` sits above `core/engines` and never the
/// other way; the two tables share the same style layer ids and class
/// names by construction, not by import.
const Map<String, List<String>> kPatinaWidthLayerClasses = {
  'Road network': [
    'motorway',
    'trunk',
    'primary',
    'secondary',
    'tertiary',
    'minor',
    'service',
  ],
  'Path': ['path'],
  'Path minor': ['path_pedestrian'],
  'Railway': ['rail'],
};

/// The style layer governing the waterway class's own width — handled
/// singly by `patina_layer_style.dart`'s `waterwayLinePaint` rather than
/// through [kPatinaWidthLayerClasses]'s per-road-class dispatch, since
/// `river` is the only waterway line class there is.
const String kPatinaWaterwayWidthLayerId = 'River';

/// Every style layer id `patina_style_palette.dart`'s width fetch extracts
/// raw JSON for — [kPatinaWidthLayerClasses]'s own keys (road/rail) plus
/// [kPatinaWaterwayWidthLayerId] (waterway).
final Set<String> kPatinaWidthLayerIds = {
  ...kPatinaWidthLayerClasses.keys,
  kPatinaWaterwayWidthLayerId,
};

/// Converts a legacy `{"stops": [[zoom, width], ...], "base": b}` width
/// function into the equivalent `["interpolate", ...]` expression. `base`
/// absent, or exactly `1` (the mapbox style spec's own default), means
/// linear interpolation; any other base is the same exponential curve the
/// legacy function used.
List<Object> legacyWidthStopsToInterpolateExpression(
  Map<String, dynamic> legacy,
) {
  final stops = (legacy['stops'] as List).cast<List<dynamic>>();
  final base = (legacy['base'] as num?)?.toDouble() ?? 1.0;
  final interpolation = base == 1.0 ? const ['linear'] : ['exponential', base];
  return [
    'interpolate',
    interpolation,
    const ['zoom'],
    for (final stop in stops) ...[
      (stop[0] as num).toDouble(),
      (stop[1] as num).toDouble(),
    ],
  ];
}

Object _normalizeWidthExpression(Object expr) => expr is Map
    ? legacyWidthStopsToInterpolateExpression(Map<String, dynamic>.from(expr))
    : expr;

/// Raised by [evaluateStyleWidthExpression] when [expr] uses an operator, or
/// a `["get", field]` read of a field besides `class`, outside this
/// evaluator's grammar. [unsupportedWidthTokens] runs the same check
/// exhaustively (every branch, not just the one a given zoom/class would
/// reach) — the gate a caller should run before trusting a layer at all,
/// rather than catching this.
class UnsupportedWidthExpression implements Exception {
  UnsupportedWidthExpression(this.tokens);

  /// The offending field name(s)/operator(s) — the same shape
  /// [unsupportedWidthTokens] returns.
  final Set<String> tokens;

  @override
  String toString() => 'UnsupportedWidthExpression($tokens)';
}

/// `null` when [input] is exactly `["get","class"]` — the only `match`
/// input this grammar supports; otherwise the token [unsupportedWidthTokens]
/// and [evaluateStyleWidthExpression] both report for it, so the two stay
/// consistent: the field name for a `["get", field]` of some other field,
/// else a generic `match` token.
String? _unsupportedMatchInputToken(Object? input) {
  if (input is List && input.length == 2 && input[0] == 'get') {
    return input[1] == 'class' ? null : '${input[1]}';
  }
  return 'match';
}

/// Every unsupported token inside [rawExpr] — a `["get", field]` read of a
/// field besides `class`, or an operator besides `interpolate`/`step`/
/// `match`, walked exhaustively across every branch (a `match` arm no
/// zoom/class combination in this session would ever reach still counts).
/// Empty means [evaluateStyleWidthExpression] can evaluate [rawExpr] at any
/// (zoom, classString) — the whole-layer translatability gate
/// `patina_layer_style.dart`'s width builders check before trusting a style
/// layer at all.
Set<String> unsupportedWidthTokens(Object rawExpr) {
  final tokens = <String>{};
  void walk(Object node) {
    if (node is! List || node.isEmpty) return;
    switch (node[0]) {
      case 'interpolate':
        for (var i = 4; i < node.length; i += 2) {
          walk(node[i]);
        }
      case 'step':
        for (var i = 2; i < node.length; i += 2) {
          walk(node[i]);
        }
      case 'match':
        final token = _unsupportedMatchInputToken(
          node.length > 1 ? node[1] : null,
        );
        if (token != null) tokens.add(token);
        for (var i = 2; i < node.length - 1; i += 2) {
          walk(node[i + 1]);
        }
        if (node.length > 2) walk(node.last);
      case 'get':
        final field = node.length > 1 ? node[1] : null;
        tokens.add(field is String ? field : 'get');
      default:
        tokens.add('${node[0]}');
    }
  }

  walk(_normalizeWidthExpression(rawExpr));
  return tokens;
}

/// One style layer's own top-level curve shape — the stop zooms its outer
/// `interpolate`/`step` node lists, and whether that node's interpolation
/// is linear ([kPatinaWidthLayerClasses]'s `["linear", n]` nonstandard form
/// counts as linear too). A bare numeric literal, or a `match` with no
/// zoom dependence at all, has no stops and counts as linear. The stop-zoom
/// union and non-linear-densify inputs `patina_layer_style.dart`'s bake
/// step needs — never walks past the top level, since a style layer legal
/// under MapLibre's own "zoom once, outermost" rule can never nest a
/// second zoom curve beneath this one.
({List<double> stopZooms, bool isLinear}) styleWidthCurveShape(Object rawExpr) {
  final expr = _normalizeWidthExpression(rawExpr);
  if (expr is! List || expr.isEmpty) {
    return (stopZooms: const [], isLinear: true);
  }
  switch (expr[0]) {
    case 'interpolate':
      final interpolation = expr[1] as List;
      return (
        stopZooms: [
          for (var i = 3; i < expr.length; i += 2) (expr[i] as num).toDouble(),
        ],
        isLinear: interpolation[0] == 'linear',
      );
    case 'step':
      return (
        stopZooms: [
          for (var i = 3; i < expr.length; i += 2) (expr[i] as num).toDouble(),
        ],
        isLinear: false,
      );
    default:
      return (stopZooms: const [], isLinear: true);
  }
}

/// Evaluates [rawExpr] — a raw style `line-width` value (MapLibre
/// expression `List`, or a legacy `{stops, base}` `Map`) — at [zoom] for a
/// feature whose `class` is [classString]. Supports: a numeric literal;
/// `["interpolate", ["linear"]|["linear", n]|["exponential", base],
/// ["zoom"], z1, out1, ...]` (`["linear", n]` is the nonstandard form the
/// live style itself emits, treated as linear); `["step", ["zoom"], out0,
/// z1, out1, ...]`; `["match", ["get","class"], case1, out1, ..., fallback]`
/// with each `out`/`fallback` evaluated recursively, so a curve's stop
/// outputs may themselves be a class match; and a legacy `{stops, base}`
/// function, interpolated the same exponential-base way MapLibre's own
/// legacy functions did. Throws [UnsupportedWidthExpression] on any other
/// operator or a `["get"]` of a field besides `class` — callers check
/// [unsupportedWidthTokens] first so this is unreachable in practice.
double evaluateStyleWidthExpression(
  Object rawExpr, {
  required double zoom,
  required String classString,
}) {
  final expr = _normalizeWidthExpression(rawExpr);
  if (expr is num) return expr.toDouble();
  final node = expr as List;
  if (node.isEmpty) throw UnsupportedWidthExpression({'$node'});
  switch (node[0]) {
    case 'interpolate':
      return _evaluateInterpolate(node, zoom: zoom, classString: classString);
    case 'step':
      return _evaluateStep(node, zoom: zoom, classString: classString);
    case 'match':
      return _evaluateMatch(node, zoom: zoom, classString: classString);
    default:
      throw UnsupportedWidthExpression(unsupportedWidthTokens(node));
  }
}

double _evaluateInterpolate(
  List<Object?> node, {
  required double zoom,
  required String classString,
}) {
  final interpolation = node[1] as List;
  final base = interpolation[0] == 'exponential'
      ? (interpolation[1] as num).toDouble()
      : 1.0;
  final stopZooms = [
    for (var i = 3; i < node.length; i += 2) (node[i] as num).toDouble(),
  ];
  final stopOutputs = [
    for (var i = 4; i < node.length; i += 2) node[i] as Object,
  ];
  double at(int i) => evaluateStyleWidthExpression(
    stopOutputs[i],
    zoom: zoom,
    classString: classString,
  );

  if (zoom <= stopZooms.first) return at(0);
  if (zoom >= stopZooms.last) return at(stopOutputs.length - 1);
  for (var i = 0; i < stopZooms.length - 1; i++) {
    if (zoom <= stopZooms[i + 1]) {
      final t = (zoom - stopZooms[i]) / (stopZooms[i + 1] - stopZooms[i]);
      return _interpolate(base: base, t: t, lo: at(i), hi: at(i + 1));
    }
  }
  return at(stopOutputs.length - 1); // unreachable
}

double _evaluateStep(
  List<Object?> node, {
  required double zoom,
  required String classString,
}) {
  var selected = node[2] as Object;
  for (var i = 3; i < node.length; i += 2) {
    if (zoom < (node[i] as num).toDouble()) break;
    selected = node[i + 1] as Object;
  }
  return evaluateStyleWidthExpression(
    selected,
    zoom: zoom,
    classString: classString,
  );
}

double _evaluateMatch(
  List<Object?> node, {
  required double zoom,
  required String classString,
}) {
  final unsupportedInput = _unsupportedMatchInputToken(
    node.length > 1 ? node[1] : null,
  );
  if (unsupportedInput != null) {
    throw UnsupportedWidthExpression({unsupportedInput});
  }
  for (var i = 2; i < node.length - 1; i += 2) {
    final caseValue = node[i];
    final matches = caseValue is List
        ? caseValue.contains(classString)
        : caseValue == classString;
    if (matches) {
      return evaluateStyleWidthExpression(
        node[i + 1] as Object,
        zoom: zoom,
        classString: classString,
      );
    }
  }
  return evaluateStyleWidthExpression(
    node.last as Object,
    zoom: zoom,
    classString: classString,
  );
}

double _interpolate({
  required double base,
  required double t,
  required double lo,
  required double hi,
}) {
  if (base == 1.0) return lo + (hi - lo) * t;
  return lo + (hi - lo) * (math.pow(base, t) - 1) / (base - 1);
}

/// Walks [expr] — any produced camera (zoom-dependent) or static paint
/// expression — and throws a [StateError] unless `["zoom"]` appears either
/// nowhere, or exactly once as the direct input of [expr] itself when
/// [expr] is a top-level `interpolate`/`step`. This is MapLibre's own
/// device-enforced rule (`line-width "zoom" expression may only be used as
/// input to a top-level "step" or "interpolate" expression`; "only one
/// zoom-based ... subexpression may be used") — the guard that was missing
/// before a nested per-class `match` of per-layer zoom curves reached
/// devices. A colour expression, which carries no `["zoom"]` at all, passes
/// trivially.
void assertCameraExpressionLegal(Object expr) {
  Object? allowedZoomSlot;
  if (expr is List && expr.isNotEmpty) {
    if (expr[0] == 'interpolate' && expr.length > 2) {
      allowedZoomSlot = expr[2];
    } else if (expr[0] == 'step' && expr.length > 1) {
      allowedZoomSlot = expr[1];
    }
  }

  var zoomCount = 0;
  void walk(Object node) {
    if (node is! List) return;
    if (node.length == 1 && node[0] == 'zoom') {
      zoomCount++;
      if (!identical(node, allowedZoomSlot)) {
        throw StateError(
          '["zoom"] may only be used as the input of the outermost '
          'interpolate/step expression: $node inside $expr',
        );
      }
      return;
    }
    for (final child in node) {
      walk(child);
    }
  }

  walk(expr);
  if (zoomCount > 1) {
    throw StateError(
      'only one zoom-based interpolate/step subexpression is allowed, '
      'found $zoomCount: $expr',
    );
  }
}
