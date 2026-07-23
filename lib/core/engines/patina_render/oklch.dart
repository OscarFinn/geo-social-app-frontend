/// OKLab/OKLCH colour math (Björn Ottosson's reference model — see
/// https://bottosson.github.io/posts/oklab/), the space the patina ramps
/// are authored and interpolated in: a hue rotation in OKLCH keeps a
/// yellow→green→teal walk visually clean at every midpoint, where RGB
/// interpolation would grey out through the middle instead. Conversion to
/// sRGB happens once at the paint boundary ([oklchToSrgb]), with chroma
/// clamped into gamut so display clipping can't bend the authored hue.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

/// A colour in OKLCH: perceptual lightness [l] (0-1 for in-gamut sRGB),
/// chroma [c] (0+, unbounded until [oklchToSrgb] clamps it into gamut), and
/// hue [h] in degrees (wraps at 360).
class OklchColor {
  const OklchColor({required this.l, required this.c, required this.h});

  final double l;
  final double c;
  final double h;
}

class _Oklab {
  const _Oklab({required this.l, required this.a, required this.b});
  final double l;
  final double a;
  final double b;
}

class _LinearRgb {
  const _LinearRgb(this.r, this.g, this.b);
  final double r;
  final double g;
  final double b;
}

/// Converts an sRGB colour (alpha ignored) to OKLCH.
OklchColor srgbToOklch(ui.Color color) => _oklabToOklch(
  _linearSrgbToOklab(
    _LinearRgb(
      _srgbChannelToLinear(color.r),
      _srgbChannelToLinear(color.g),
      _srgbChannelToLinear(color.b),
    ),
  ),
);

/// Converts an OKLCH colour to sRGB. When [clampChroma] (default `true`),
/// an out-of-gamut colour has its chroma reduced — at the same lightness
/// and hue — down to the sRGB gamut boundary, so clipping can never shift
/// the authored hue.
ui.Color oklchToSrgb(
  OklchColor oklch, {
  double alpha = 1.0,
  bool clampChroma = true,
}) {
  final resolved = clampChroma ? _clampChromaToGamut(oklch) : oklch;
  final linear = _oklabToLinearSrgb(_oklchToOklab(resolved));
  return ui.Color.from(
    alpha: alpha,
    red: _linearChannelToSrgb(linear.r),
    green: _linearChannelToSrgb(linear.g),
    blue: _linearChannelToSrgb(linear.b),
  );
}

/// Interpolates two OKLCH colours: lightness and chroma linearly, hue along
/// whichever arc between [a.h] and [b.h] is shorter (never the long way
/// round the 360° wheel), so a ramp crossing the 350°→10° seam takes the
/// direct route through 0° instead of the long way through 180°.
OklchColor lerpOklch(OklchColor a, OklchColor b, double t) => OklchColor(
  l: a.l + (b.l - a.l) * t,
  c: a.c + (b.c - a.c) * t,
  h: _lerpHueShortest(a.h, b.h, t),
);

double _lerpHueShortest(double a, double b, double t) {
  var delta = (b - a) % 360;
  if (delta > 180) delta -= 360;
  return (a + delta * t) % 360;
}

/// A fixed per-channel shift applied to an already-resolved [OklchColor] —
/// e.g. the per-ground-class variants [applyOklchOffset] derives from a
/// cell's own resolved ground colour, one delta per channel, `0` (no
/// shift) by default on each.
class OklchOffset {
  const OklchOffset({this.deltaL = 0, this.deltaC = 0, this.deltaH = 0});

  final double deltaL;
  final double deltaC;
  final double deltaH;
}

/// Shifts [base] by [offset], clamping the resulting chroma to `>= 0`.
/// Runs before [oklchToSrgb], which separately clamps chroma into the sRGB
/// gamut — this clamp only rules out a negative chroma, which gamut
/// clamping was never designed to receive.
OklchColor applyOklchOffset(OklchColor base, OklchOffset offset) => OklchColor(
  l: base.l + offset.deltaL,
  c: math.max(0.0, base.c + offset.deltaC),
  h: (base.h + offset.deltaH) % 360,
);

OklchColor _oklabToOklch(_Oklab lab) {
  final c = math.sqrt(lab.a * lab.a + lab.b * lab.b);
  final h = math.atan2(lab.b, lab.a) * 180 / math.pi;
  return OklchColor(l: lab.l, c: c, h: h % 360);
}

_Oklab _oklchToOklab(OklchColor oklch) {
  final hRad = oklch.h * math.pi / 180;
  return _Oklab(
    l: oklch.l,
    a: oklch.c * math.cos(hRad),
    b: oklch.c * math.sin(hRad),
  );
}

// Ottosson's published linear-sRGB -> LMS' (M1) matrix, applied before the
// cube root.
_Oklab _linearSrgbToOklab(_LinearRgb rgb) {
  final l = 0.4122214708 * rgb.r + 0.5363325363 * rgb.g + 0.0514459929 * rgb.b;
  final m = 0.2119034982 * rgb.r + 0.6806995451 * rgb.g + 0.1073969566 * rgb.b;
  final s = 0.0883024619 * rgb.r + 0.2817188376 * rgb.g + 0.6299787005 * rgb.b;

  final l_ = _cbrt(l);
  final m_ = _cbrt(m);
  final s_ = _cbrt(s);

  // M2: LMS' -> OKLab.
  return _Oklab(
    l: 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
    a: 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
    b: 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_,
  );
}

// Inverse M2 followed by the cube, then inverse M1 — the exact reverse of
// _linearSrgbToOklab.
_LinearRgb _oklabToLinearSrgb(_Oklab lab) {
  final l_ = lab.l + 0.3963377774 * lab.a + 0.2158037573 * lab.b;
  final m_ = lab.l - 0.1055613458 * lab.a - 0.0638541728 * lab.b;
  final s_ = lab.l - 0.0894841775 * lab.a - 1.2914855480 * lab.b;

  final l = l_ * l_ * l_;
  final m = m_ * m_ * m_;
  final s = s_ * s_ * s_;

  return _LinearRgb(
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
  );
}

double _cbrt(double x) =>
    x < 0 ? -math.pow(-x, 1 / 3).toDouble() : math.pow(x, 1 / 3).toDouble();

double _srgbChannelToLinear(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _linearChannelToSrgb(double linear) {
  final c = linear.clamp(0.0, 1.0);
  return c <= 0.0031308
      ? c * 12.92
      : 1.055 * math.pow(c, 1 / 2.4).toDouble() - 0.055;
}

/// A channel is treated as in-gamut within this tolerance of `[0, 1]` —
/// large enough to absorb float error at the exact gamut boundary, small
/// enough not to visibly matter (well under a single 8-bit step).
const double _kGamutTolerance = 1e-4;

bool _inGamut(_LinearRgb rgb) =>
    rgb.r >= -_kGamutTolerance &&
    rgb.r <= 1 + _kGamutTolerance &&
    rgb.g >= -_kGamutTolerance &&
    rgb.g <= 1 + _kGamutTolerance &&
    rgb.b >= -_kGamutTolerance &&
    rgb.b <= 1 + _kGamutTolerance;

/// Bisects chroma down to the sRGB gamut boundary at constant lightness and
/// hue. 24 iterations halve an initial chroma of up to a few units to well
/// under [_kGamutTolerance]'s precision.
OklchColor _clampChromaToGamut(OklchColor oklch) {
  if (oklch.c <= 0) return oklch;
  if (_inGamut(_oklabToLinearSrgb(_oklchToOklab(oklch)))) return oklch;

  var lo = 0.0;
  var hi = oklch.c;
  for (var i = 0; i < 24; i++) {
    final mid = (lo + hi) / 2;
    final candidate = OklchColor(l: oklch.l, c: mid, h: oklch.h);
    if (_inGamut(_oklabToLinearSrgb(_oklchToOklab(candidate)))) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return OklchColor(l: oklch.l, c: lo, h: oklch.h);
}
