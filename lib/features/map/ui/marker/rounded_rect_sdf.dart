/// Pure signed-distance geometry for a rounded rectangle, plus the byte
/// encoding MapLibre's SDF symbol shader expects on the alpha channel of a
/// registered `sdf: true` image.
///
/// The encoding isn't a free choice: MapLibre Native's symbol shader reads
/// only the alpha channel of an SDF image and thresholds it against a
/// hard-coded edge value, so a registered image must place that exact value
/// at the shape's true boundary or the recoloured icon renders with its edge
/// in the wrong place — shrunk, blown out, or a soft blob depending on how
/// far off. Confirmed directly in both binaries this app links against —
/// the Android AAR's GLSL (`android-sdk-opengl-13.1.0.aar`'s bundled
/// `libmaplibre.so`) and the iOS xcframework's Metal shader (vendored via
/// Swift Package Manager, resolved at 6.25.1) — carry the identical
/// constant. [kSdfEdgeByte] and [encodeSdfAlpha] below implement that
/// contract; see their own doc comments for the derivation.
library;

import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

/// Signed distance in px from [point] to the edge of a rounded rectangle
/// spanning `(0, 0)` to `(size.width, size.height)` with corner radius
/// [radius] — positive outside the shape, negative inside, zero exactly on
/// the boundary. [radius] must not exceed half of [size]'s shorter side.
///
/// Closed form (a standard rounded-box distance function): shrink the box by
/// [radius] on every side, measure the ordinary box distance to that inset
/// box, then subtract [radius] back out — which is what turns the box's
/// mitred corners into round ones instead of just padding the whole shape.
double roundedRectSignedDistance(Offset point, Size size, double radius) {
  final center = Offset(size.width / 2, size.height / 2);
  final halfExtent = Offset(size.width / 2 - radius, size.height / 2 - radius);
  final p = point - center;
  final q = Offset(p.dx.abs() - halfExtent.dx, p.dy.abs() - halfExtent.dy);
  final outside = Offset(math.max(q.dx, 0), math.max(q.dy, 0)).distance;
  final inside = math.min(math.max(q.dx, q.dy), 0.0);
  return outside + inside - radius;
}

/// The alpha byte (0-255) MapLibre's SDF symbol shader treats as exactly on
/// the shape's edge — below it a pixel fades toward transparent (outside),
/// above it toward opaque (inside).
///
/// Read directly off the shader's own threshold constant,
/// `(256.0 - 64.0) / 256.0 == 0.75`; 191 is `0.75 * 255` rounded to the
/// nearest byte (8-bit textures normalise as `byte / 255`, so 0.75 itself
/// isn't exactly representable). The split is deliberately asymmetric — 191
/// of 255 levels fall outside the edge, only 64 inside — because the same
/// shader reuses the outside headroom for halo effects, which draw beyond
/// the shape boundary; a plain 128-centred ramp (the naive guess) would
/// place the edge in the wrong spot entirely.
const kSdfEdgeByte = 191;

/// Distance, in px, over which [encodeSdfAlpha] ramps from the fully-inside
/// byte (255) through [kSdfEdgeByte] to fully-outside (0). Wide enough that
/// upscaling the icon a little doesn't visibly step at 8-bit precision, but
/// otherwise a free choice — unlike [kSdfEdgeByte], nothing in the shader
/// mandates a particular spread for a custom icon. Tunable.
const kDefaultSdfSpreadPx = 6.0;

/// Encodes [signedDistancePx] (as returned by [roundedRectSignedDistance])
/// as an SDF alpha byte: 255 at `-spreadPx` (deep inside) and beyond, 0 at
/// `+spreadPx` (deep outside) and beyond, [kSdfEdgeByte] at distance zero,
/// linear in between on each side.
int encodeSdfAlpha(
  double signedDistancePx, {
  double spreadPx = kDefaultSdfSpreadPx,
}) {
  if (signedDistancePx <= -spreadPx) return 255;
  if (signedDistancePx >= spreadPx) return 0;
  if (signedDistancePx <= 0) {
    final t = -signedDistancePx / spreadPx;
    return (kSdfEdgeByte + t * (255 - kSdfEdgeByte)).round();
  }
  final t = signedDistancePx / spreadPx;
  return (kSdfEdgeByte * (1 - t)).round();
}
