import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/features/map/ui/marker/cluster_preview_image.dart';

const _borderWidthPx = 4.0;
const _frameBorderColor = ui.Color(0xFFFFFFFF);
const _contentFillColor = ui.Color(0xFFF2F2F2);
const _loadingFillColor = ui.Color(0xFFD8D8D8);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('output decodes at exactly size * scale', (tester) async {
    await tester.runAsync(() async {
      for (final (size, scale) in const [
        (ui.Size(81, 53), 1.5),
        (ui.Size(140, 56), 1.0),
      ]) {
        final bytes = await composeClusterPreviewImage(
          variant: ClusterPreviewVariant.loading,
          size: size,
          scale: scale,
        );
        final decoded = await _decodePng(bytes);
        expect(decoded.width, (size.width * scale).ceil());
        expect(decoded.height, (size.height * scale).ceil());
      }
    });
  });

  testWidgets(
    "the loading variant matches the photo form's loaded geometry exactly",
    (tester) async {
      await tester.runAsync(() async {
        const size = ui.Size(80, 80);
        final image = await _solidPng(60, 60, const ui.Color(0xFF3366CC));
        await _expectLoadingMatchesLoaded(
          loadedVariant: ClusterPreviewVariant.photo,
          size: size,
          imageBytes: image,
        );
      });
    },
  );

  testWidgets(
    "the loading variant matches the text form's loaded geometry exactly",
    (tester) async {
      await tester.runAsync(() async {
        await _expectLoadingMatchesLoaded(
          loadedVariant: ClusterPreviewVariant.text,
          size: const ui.Size(140, 56),
          textSnippet: 'The opening line of the post body, cut short.',
        );
      });
    },
  );

  testWidgets(
    'the frame border sits entirely inside the bitmap, all the way around',
    (tester) async {
      const size = ui.Size(80, 80);
      await tester.runAsync(() async {
        final bytes = await composeClusterPreviewImage(
          variant: ClusterPreviewVariant.loading,
          size: size,
          borderWidthPx: _borderWidthPx,
          frameBorderColor: _frameBorderColor,
          loadingFillColor: _loadingFillColor,
        );
        final decoded = await _decodePng(bytes);
        final raw = await _rawRgba(decoded);
        final width = decoded.width;
        final borderColor = _colorBytes(_frameBorderColor);

        for (final point in _perimeterProbePoints(size)) {
          expect(
            _pixelAt(raw, width, point.dx.round(), point.dy.round()),
            borderColor,
            reason:
                'outermost pixel at $point should be the border colour — a '
                'stroke centred on the frame rect would clip its outer half',
          );
        }

        final justInside = _borderWidthPx.round();
        final midY = (size.height / 2).round();
        expect(
          _pixelAt(raw, width, justInside, midY),
          isNot(borderColor),
          reason:
              'past the stroked band (borderWidthPx in from the edge) the '
              'fill colour should show through — the stroke must not spill '
              'inward past its own width either',
        );
      });
    },
  );

  testWidgets(
    'a missing imageBytes still composes a flat photo frame instead of failing',
    (tester) async {
      const size = ui.Size(80, 80);
      await tester.runAsync(() async {
        final bytes = await composeClusterPreviewImage(
          variant: ClusterPreviewVariant.photo,
          size: size,
          contentFillColor: _contentFillColor,
        );
        final decoded = await _decodePng(bytes);
        final raw = await _rawRgba(decoded);
        final center = ui.Offset(size.width / 2, size.height / 2);
        expect(
          _pixelAt(raw, decoded.width, center.dx.round(), center.dy.round()),
          _colorBytes(_contentFillColor),
        );
      });
    },
  );

  testWidgets(
    'a missing textSnippet still composes a flat text frame instead of failing',
    (tester) async {
      const size = ui.Size(140, 56);
      await tester.runAsync(() async {
        final bytes = await composeClusterPreviewImage(
          variant: ClusterPreviewVariant.text,
          size: size,
          contentFillColor: _contentFillColor,
        );
        final decoded = await _decodePng(bytes);
        final raw = await _rawRgba(decoded);
        final center = ui.Offset(size.width / 2, size.height / 2);
        expect(
          _pixelAt(raw, decoded.width, center.dx.round(), center.dy.round()),
          _colorBytes(_contentFillColor),
        );
      });
    },
  );

  testWidgets(
    'photo content is cover-cropped to the frame, matching its own aspect '
    'rather than the source image\'s',
    (tester) async {
      const size = ui.Size(100, 100);
      const bandColors = [
        ui.Color(0xFFFF0000),
        ui.Color(0xFF00FF00),
        ui.Color(0xFF0000FF),
      ];
      await tester.runAsync(() async {
        // A 3:1 source cropped to a 1:1 frame keeps only its centre band —
        // matching `_drawCover`'s own visibleWidth formula — so the frame
        // fills with pure green rather than the outer red/blue bands.
        final image = await _bandedPng(
          width: (size.width * bandColors.length).round(),
          height: size.height.round(),
          colors: bandColors,
        );
        final bytes = await composeClusterPreviewImage(
          variant: ClusterPreviewVariant.photo,
          size: size,
          imageBytes: image,
        );
        final decoded = await _decodePng(bytes);
        final raw = await _rawRgba(decoded);
        final center = ui.Offset(size.width / 2, size.height / 2);
        expect(
          _pixelAt(raw, decoded.width, center.dx.round(), center.dy.round()),
          _colorBytes(bandColors[1]),
        );
      });
    },
  );

  group('settle profiling', () {
    testWidgets('records a PNG encode sample when enabled', (tester) async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      await tester.runAsync(() async {
        await composeClusterPreviewImage(
          variant: ClusterPreviewVariant.loading,
          size: const ui.Size(80, 80),
        );
      });

      expect(settleProfiler.records.single.pngEncodeMs, hasLength(1));
    });

    testWidgets('records nothing when disabled', (tester) async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: false);
      addTearDown(() => settleProfiler = original);

      await tester.runAsync(() async {
        await composeClusterPreviewImage(
          variant: ClusterPreviewVariant.loading,
          size: const ui.Size(80, 80),
        );
      });

      expect(settleProfiler.records, isEmpty);
    });
  });
}

/// The outer pixel ring all the way around [size]'s edge — both corners and
/// edge midpoints — so a probe against it catches a stroke clipped to a
/// flat side just as readily as one clipped at a corner.
List<ui.Offset> _perimeterProbePoints(ui.Size size) {
  final right = size.width - 1;
  final bottom = size.height - 1;
  final midX = size.width / 2;
  final midY = size.height / 2;
  return [
    const ui.Offset(0, 0),
    ui.Offset(right, 0),
    ui.Offset(0, bottom),
    ui.Offset(right, bottom),
    ui.Offset(midX, 0),
    ui.Offset(midX, bottom),
    ui.Offset(0, midY),
    ui.Offset(right, midY),
  ];
}

/// Composes [loadedVariant] (with real content) and
/// [ClusterPreviewVariant.loading] (with none) at the same [size], then
/// checks that the straight-edged frame border landed on identical pixels
/// either way. That draw uses opaque paint over a full pixel at the sampled
/// points, so this holds regardless of what content sits underneath, and
/// also checks that the interior differs once content lands.
Future<void> _expectLoadingMatchesLoaded({
  required ClusterPreviewVariant loadedVariant,
  required ui.Size size,
  Uint8List? imageBytes,
  String? textSnippet,
}) async {
  Future<Uint8List> compose(
    ClusterPreviewVariant variant, {
    Uint8List? imageBytes,
    String? textSnippet,
  }) => composeClusterPreviewImage(
    variant: variant,
    size: size,
    imageBytes: imageBytes,
    textSnippet: textSnippet,
    borderWidthPx: _borderWidthPx,
    frameBorderColor: _frameBorderColor,
    contentFillColor: _contentFillColor,
    loadingFillColor: _loadingFillColor,
  );

  final loading = await _decodePng(
    await compose(ClusterPreviewVariant.loading),
  );
  final loaded = await _decodePng(
    await compose(
      loadedVariant,
      imageBytes: imageBytes,
      textSnippet: textSnippet,
    ),
  );

  expect(loaded.width, loading.width);
  expect(loaded.height, loading.height);

  final loadingRaw = await _rawRgba(loading);
  final loadedRaw = await _rawRgba(loaded);
  final width = loading.width;

  for (final point in _perimeterProbePoints(size)) {
    final x = point.dx.round();
    final y = point.dy.round();
    expect(
      _pixelAt(loadedRaw, width, x, y),
      _pixelAt(loadingRaw, width, x, y),
      reason: 'border pixel at $point should match between loading and loaded',
    );
  }

  final center = ui.Offset(size.width / 2, size.height / 2);
  expect(
    _pixelAt(loadedRaw, width, center.dx.round(), center.dy.round()),
    isNot(_pixelAt(loadingRaw, width, center.dx.round(), center.dy.round())),
    reason: 'the interior fill should differ once content lands',
  );
}

Future<Uint8List> _solidPng(int width, int height, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// A source image of [width]x[height] split into equal-width vertical bands,
/// one per entry in [colors] — lets a cover-crop assertion probe exactly
/// which slice of the source survived the crop.
Future<Uint8List> _bandedPng({
  required int width,
  required int height,
  required List<ui.Color> colors,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final bandWidth = width / colors.length;
  for (var i = 0; i < colors.length; i++) {
    canvas.drawRect(
      ui.Rect.fromLTWH(i * bandWidth, 0, bandWidth, height.toDouble()),
      ui.Paint()..color = colors[i],
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

Future<ui.Image> _decodePng(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

Future<ByteData> _rawRgba(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return data!;
}

List<int> _pixelAt(ByteData raw, int width, int x, int y) {
  final offset = (y * width + x) * 4;
  return [
    raw.getUint8(offset),
    raw.getUint8(offset + 1),
    raw.getUint8(offset + 2),
    raw.getUint8(offset + 3),
  ];
}

List<int> _colorBytes(ui.Color color) {
  final argb = color.toARGB32();
  return [
    (argb >> 16) & 0xFF,
    (argb >> 8) & 0xFF,
    argb & 0xFF,
    (argb >> 24) & 0xFF,
  ];
}
