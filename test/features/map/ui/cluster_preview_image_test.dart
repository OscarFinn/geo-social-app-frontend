import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/features/map/ui/cluster_preview_image.dart';

const _tunables = (
  avatarDiameterPx: 24.0,
  avatarOverlapFraction: 0.4,
  riserLengthPx: 16.0,
  riserWidthPx: 3.0,
  borderWidthPx: 2.0,
  avatarBorderWidthPx: 2.0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('output decodes at the requested pixel dimensions', () async {
    const size = ui.Size(80, 80);
    final layout = computeClusterPreviewLayout(
      size: size,
      avatarDiameterPx: _tunables.avatarDiameterPx,
      avatarOverlapFraction: _tunables.avatarOverlapFraction,
      riserLengthPx: _tunables.riserLengthPx,
      riserWidthPx: _tunables.riserWidthPx,
      bleedPx: _tunables.avatarBorderWidthPx,
    );

    final bytes = await composeClusterPreviewImage(
      variant: ClusterPreviewVariant.loading,
      size: size,
      avatarDiameterPx: _tunables.avatarDiameterPx,
      avatarOverlapFraction: _tunables.avatarOverlapFraction,
      riserLengthPx: _tunables.riserLengthPx,
      riserWidthPx: _tunables.riserWidthPx,
      borderWidthPx: _tunables.borderWidthPx,
      avatarBorderWidthPx: _tunables.avatarBorderWidthPx,
    );
    final decoded = await _decodePng(bytes);

    expect(decoded.width, layout.canvasSize.width.ceil());
    expect(decoded.height, layout.canvasSize.height.ceil());
  });

  test('same inputs give identical bytes', () async {
    final image = await _solidPng(40, 40, const ui.Color(0xFF3366CC));
    final avatar = await _solidPng(20, 20, const ui.Color(0xFFCC3366));

    Future<Uint8List> compose() => composeClusterPreviewImage(
      variant: ClusterPreviewVariant.photo,
      size: const ui.Size(80, 80),
      imageBytes: image,
      avatarBytes: avatar,
      avatarDiameterPx: _tunables.avatarDiameterPx,
      avatarOverlapFraction: _tunables.avatarOverlapFraction,
      riserLengthPx: _tunables.riserLengthPx,
      riserWidthPx: _tunables.riserWidthPx,
      borderWidthPx: _tunables.borderWidthPx,
      avatarBorderWidthPx: _tunables.avatarBorderWidthPx,
    );

    final a = await compose();
    final b = await compose();

    expect(a, equals(b));
  });

  test('photo and text variants differ in dimensions', () async {
    final photoBytes = await composeClusterPreviewImage(
      variant: ClusterPreviewVariant.photo,
      size: const ui.Size(80, 80),
      avatarDiameterPx: _tunables.avatarDiameterPx,
      avatarOverlapFraction: _tunables.avatarOverlapFraction,
      riserLengthPx: _tunables.riserLengthPx,
      riserWidthPx: _tunables.riserWidthPx,
      borderWidthPx: _tunables.borderWidthPx,
      avatarBorderWidthPx: _tunables.avatarBorderWidthPx,
    );
    final textBytes = await composeClusterPreviewImage(
      variant: ClusterPreviewVariant.text,
      size: const ui.Size(140, 56),
      textSnippet: 'The opening line of the post body, cut short.',
      avatarDiameterPx: _tunables.avatarDiameterPx,
      avatarOverlapFraction: _tunables.avatarOverlapFraction,
      riserLengthPx: _tunables.riserLengthPx,
      riserWidthPx: _tunables.riserWidthPx,
      borderWidthPx: _tunables.borderWidthPx,
      avatarBorderWidthPx: _tunables.avatarBorderWidthPx,
    );

    final photo = await _decodePng(photoBytes);
    final text = await _decodePng(textBytes);

    expect(photo.width, isNot(equals(text.width)));
    expect(photo.height, isNot(equals(text.height)));
  });

  test("the loading variant matches the photo form's loaded geometry exactly", () async {
    final image = await _solidPng(60, 60, const ui.Color(0xFF3366CC));
    final avatar = await _solidPng(30, 30, const ui.Color(0xFFCC3366));
    await _expectLoadingMatchesLoaded(
      loadedVariant: ClusterPreviewVariant.photo,
      size: const ui.Size(80, 80),
      imageBytes: image,
      avatarBytes: avatar,
    );
  });

  test("the loading variant matches the text form's loaded geometry exactly", () async {
    final avatar = await _solidPng(30, 30, const ui.Color(0xFFCC3366));
    await _expectLoadingMatchesLoaded(
      loadedVariant: ClusterPreviewVariant.text,
      size: const ui.Size(140, 56),
      textSnippet: 'The opening line of the post body, cut short.',
      avatarBytes: avatar,
    );
  });

  group('settle profiling', () {
    test('records a PNG encode sample when enabled', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      await composeClusterPreviewImage(
        variant: ClusterPreviewVariant.loading,
        size: const ui.Size(80, 80),
        avatarDiameterPx: _tunables.avatarDiameterPx,
        avatarOverlapFraction: _tunables.avatarOverlapFraction,
        riserLengthPx: _tunables.riserLengthPx,
        riserWidthPx: _tunables.riserWidthPx,
        borderWidthPx: _tunables.borderWidthPx,
        avatarBorderWidthPx: _tunables.avatarBorderWidthPx,
      );

      expect(settleProfiler.records.single.pngEncodeMs, hasLength(1));
    });

    test('records nothing when disabled', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: false);
      addTearDown(() => settleProfiler = original);

      await composeClusterPreviewImage(
        variant: ClusterPreviewVariant.loading,
        size: const ui.Size(80, 80),
        avatarDiameterPx: _tunables.avatarDiameterPx,
        avatarOverlapFraction: _tunables.avatarOverlapFraction,
        riserLengthPx: _tunables.riserLengthPx,
        riserWidthPx: _tunables.riserWidthPx,
        borderWidthPx: _tunables.borderWidthPx,
        avatarBorderWidthPx: _tunables.avatarBorderWidthPx,
      );

      expect(settleProfiler.records, isEmpty);
    });
  });
}

/// Composes [loadedVariant] (with real content) and [ClusterPreviewVariant.loading]
/// (with none) at the same [size] and tunables, then checks that the
/// straight-edged structural draws — the frame border and the riser — landed
/// on identical pixels either way. Those draws use opaque paint over a full
/// pixel at the sampled points, so this holds regardless of what content
/// sits underneath. The avatar ring is excluded: on a circle's curved
/// boundary, anti-aliasing blends fractional coverage with whatever's
/// beneath even at identical geometry, so a same-pixel assertion there would
/// fail on rendering, not on layout.
Future<void> _expectLoadingMatchesLoaded({
  required ClusterPreviewVariant loadedVariant,
  required ui.Size size,
  Uint8List? imageBytes,
  Uint8List? avatarBytes,
  String? textSnippet,
}) async {
  final layout = computeClusterPreviewLayout(
    size: size,
    avatarDiameterPx: _tunables.avatarDiameterPx,
    avatarOverlapFraction: _tunables.avatarOverlapFraction,
    riserLengthPx: _tunables.riserLengthPx,
    riserWidthPx: _tunables.riserWidthPx,
    bleedPx: _tunables.avatarBorderWidthPx,
  );

  Future<Uint8List> compose(
    ClusterPreviewVariant variant, {
    Uint8List? imageBytes,
    Uint8List? avatarBytes,
    String? textSnippet,
  }) => composeClusterPreviewImage(
    variant: variant,
    size: size,
    imageBytes: imageBytes,
    avatarBytes: avatarBytes,
    textSnippet: textSnippet,
    avatarDiameterPx: _tunables.avatarDiameterPx,
    avatarOverlapFraction: _tunables.avatarOverlapFraction,
    riserLengthPx: _tunables.riserLengthPx,
    riserWidthPx: _tunables.riserWidthPx,
    borderWidthPx: _tunables.borderWidthPx,
    avatarBorderWidthPx: _tunables.avatarBorderWidthPx,
  );

  final loading = await _decodePng(
    await compose(ClusterPreviewVariant.loading),
  );
  final loaded = await _decodePng(
    await compose(
      loadedVariant,
      imageBytes: imageBytes,
      avatarBytes: avatarBytes,
      textSnippet: textSnippet,
    ),
  );

  expect(loaded.width, loading.width);
  expect(loaded.height, loading.height);

  final loadingRaw = await _rawRgba(loading);
  final loadedRaw = await _rawRgba(loaded);
  final width = loading.width;

  final riserPoint = layout.riserRect.center;
  final borderPoint = ui.Offset(
    layout.frameRect.center.dx,
    layout.frameRect.bottom,
  );

  for (final point in [riserPoint, borderPoint]) {
    final x = point.dx.round();
    final y = point.dy.round();
    expect(
      _pixelAt(loadedRaw, width, x, y),
      _pixelAt(loadingRaw, width, x, y),
      reason: 'pixel at $point should match between loading and loaded',
    );
  }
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
