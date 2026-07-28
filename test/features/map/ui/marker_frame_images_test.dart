import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/ui/marker/marker_frame_images.dart';
import 'package:geo_social/features/map/ui/marker/marker_style.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('computeSkeletonBarRects', () {
    test('stacks bars top to bottom, indented from the avatar column', () {
      final rects = computeSkeletonBarRects(
        size: const ui.Size(176, 56),
        leftPx: 40,
        topPx: 8,
        rightPx: 8,
        barHeightPx: 8,
        barGapPx: 6,
        widthFractions: const [1.0, 0.6],
      );

      expect(rects, [
        const ui.Rect.fromLTWH(40, 8, 128, 8),
        const ui.Rect.fromLTWH(40, 22, 76.8, 8),
      ]);
    });

    test('one rect per width fraction', () {
      final rects = computeSkeletonBarRects(
        size: const ui.Size(200, 56),
        leftPx: 0,
        topPx: 8,
        rightPx: 8,
        barHeightPx: 8,
        barGapPx: 6,
        widthFractions: const [1.0, 0.5, 0.25],
      );
      expect(rects, hasLength(3));
    });

    test('bars begin at the style\'s text inset', () {
      // The agreement that stops a marker jumping when its post resolves:
      // placeholder bars start where the real text will.
      const style = MarkerStyle(textInsetPx: 22);
      final rects = skeletonBarRectsFor(style, const ui.Size(176, 56));
      expect(rects.first.left, 22);
    });
  });

  group('byte output dimensions', () {
    for (final scale in [1.0, 2.0]) {
      test('every composed image decodes at size * $scale', () async {
        const photoSize = ui.Size(80, 80);
        const textSize = ui.Size(176, 56);

        final photoFrame = await _decodePng(
          await composeMarkerFrameSdfImage(size: photoSize, scale: scale),
        );
        final textFrame = await _decodePng(
          await composeMarkerFrameSdfImage(size: textSize, scale: scale),
        );
        final photoSkeleton = await _decodePng(
          await composePhotoSkeletonImage(size: photoSize, scale: scale),
        );
        final textSkeleton = await _decodePng(
          await composeTextSkeletonImage(size: textSize, scale: scale),
        );

        expect(photoFrame.width, (photoSize.width * scale).ceil());
        expect(photoFrame.height, (photoSize.height * scale).ceil());
        expect(textFrame.width, (textSize.width * scale).ceil());
        expect(textFrame.height, (textSize.height * scale).ceil());
        expect(photoSkeleton.width, (photoSize.width * scale).ceil());
        expect(photoSkeleton.height, (photoSize.height * scale).ceil());
        expect(textSkeleton.width, (textSize.width * scale).ceil());
        expect(textSkeleton.height, (textSize.height * scale).ceil());
      });
    }
  });

  group('composeMarkerFrameSdfImage', () {
    test(
      'deep inside the shape is near-opaque and deep outside near-transparent',
      () async {
        const size = ui.Size(80, 80);
        // Radius and spread are pinned, and chosen so both sample points sit
        // well clear of the ramp: the corner is ~9.9px outside the shape
        // against a 4px spread. Left to the defaults, this asserts a hard
        // threshold on a value those two tunables move — at a radius of 8 the
        // corner falls inside the ramp and reads mid-scale, not zero.
        final bytes = await composeMarkerFrameSdfImage(
          size: size,
          style: const MarkerStyle(cornerRadiusPx: 24),
          spreadPx: 4,
        );
        final image = await _decodePng(bytes);
        final raw = await _rawRgba(image);

        final center = _pixelAt(raw, image.width, 40, 40);
        final corner = _pixelAt(raw, image.width, 0, 0);

        expect(center[3], greaterThan(245));
        expect(corner[3], lessThan(10));
        // RGB carries no information for an SDF image — only alpha is read by
        // the shader — but is set to white rather than left at whatever the
        // buffer happened to contain.
        expect(center.sublist(0, 3), [255, 255, 255]);
      },
    );

    test('same inputs give identical bytes', () async {
      const size = ui.Size(80, 80);
      final a = await composeMarkerFrameSdfImage(size: size);
      final b = await composeMarkerFrameSdfImage(size: size);
      expect(a, equals(b));
    });

    test('photo and text frames differ in dimensions', () async {
      final photo = await _decodePng(
        await composeMarkerFrameSdfImage(size: const ui.Size(80, 80)),
      );
      final text = await _decodePng(
        await composeMarkerFrameSdfImage(size: const ui.Size(176, 56)),
      );
      expect(photo.width, isNot(equals(text.width)));
      expect(photo.height, isNot(equals(text.height)));
    });
  });

  // Corner radius is pinned large so pixel (0,0) sits unambiguously outside
  // the rounded shape — at a small radius it falls inside and the corner
  // assertions below invert. Every other value an assertion reads is pinned
  // for the same reason.
  const skeletonStyle = MarkerStyle(
    cornerRadiusPx: 24,
    frameColor: ui.Color(0xFFFFFFFF),
    textInsetPx: 16,
    skeletonGradientTopColor: ui.Color(0xFFE6E6E6),
    skeletonGradientBottomColor: ui.Color(0xFFCCCCCC),
    skeletonBarColor: ui.Color(0xFFCCCCCC),
    skeletonAvatarColor: ui.Color(0xFFB8B8B8),
    skeletonAvatarDiameterPx: 20,
    skeletonAvatarInsetPx: 6,
    skeletonBarPaddingPx: 8,
    skeletonBarHeightPx: 8,
    skeletonBarGapPx: 6,
    skeletonBarWidthFractions: [1.0, 0.6],
  );

  /// Centre of the skeleton avatar placeholder for a frame of [size], derived
  /// from the same fields the composer draws it from.
  ui.Offset avatarCentre(MarkerStyle style, ui.Size size) {
    final radius = style.skeletonAvatarDiameterPx / 2;
    return ui.Offset(
      style.skeletonAvatarInsetPx + radius,
      size.height - style.skeletonAvatarInsetPx - radius,
    );
  }

  group('composePhotoSkeletonImage', () {
    test('fills the frame and carries the avatar placeholder', () async {
      const size = ui.Size(80, 80);
      final image = await _decodePng(
        await composePhotoSkeletonImage(size: size, style: skeletonStyle),
      );
      final raw = await _rawRgba(image);

      final centre = avatarCentre(skeletonStyle, size);
      final corner = _pixelAt(raw, image.width, 0, 0);
      // Horizontally centred and just inside the top edge: clear of both
      // rounded top corners at the pinned radius.
      final panel = _pixelAt(raw, image.width, size.width ~/ 2, 5);
      final avatarCenter = _pixelAt(
        raw,
        image.width,
        centre.dx.round(),
        centre.dy.round(),
      );

      expect(corner[3], lessThan(10));
      expect(panel[3], 255);
      expect(avatarCenter, [..._rgb(skeletonStyle.skeletonAvatarColor), 255]);
    });
  });

  group('composeTextSkeletonImage', () {
    test('frame colour with grey bars and the avatar placeholder', () async {
      const size = ui.Size(176, 56);
      final image = await _decodePng(
        await composeTextSkeletonImage(size: size, style: skeletonStyle),
      );
      final raw = await _rawRgba(image);

      final bars = skeletonBarRectsFor(skeletonStyle, size);
      final centre = avatarCentre(skeletonStyle, size);
      // Bare frame: below the last bar, right of the avatar's column, and
      // inset from the rounded corner — derived rather than hardcoded, so
      // retuning the bars or the avatar can't quietly park this probe on
      // top of one of them.
      final emptyPoint = ui.Offset(
        size.width - skeletonStyle.cornerRadiusPx - 10,
        bars.last.bottom + 6,
      );

      final background = _pixelAt(
        raw,
        image.width,
        emptyPoint.dx.round(),
        emptyPoint.dy.round(),
      );
      final barPixel = _pixelAt(
        raw,
        image.width,
        bars.first.center.dx.round(),
        bars.first.center.dy.round(),
      );
      final avatarCenter = _pixelAt(
        raw,
        image.width,
        centre.dx.round(),
        centre.dy.round(),
      );

      expect(background, [..._rgb(skeletonStyle.frameColor), 255]);
      expect(barPixel, [..._rgb(skeletonStyle.skeletonBarColor), 255]);
      expect(avatarCenter, [..._rgb(skeletonStyle.skeletonAvatarColor), 255]);
    });
  });

  group('markerFrameImageList', () {
    test('names the four images and flags only the frames as SDF', () async {
      final images = await composeMarkerFrameImages();
      final list = markerFrameImageList(images);

      expect(list.map((i) => i.name), [
        kMarkerFramePhotoImage,
        kMarkerFrameTextImage,
        kMarkerFramePhotoSkeletonImage,
        kMarkerFrameTextSkeletonImage,
      ]);
      expect(list.map((i) => i.sdf), [true, true, false, false]);
      expect(list[0].bytes, same(images.photoFrame));
      expect(list[1].bytes, same(images.textFrame));
      expect(list[2].bytes, same(images.photoSkeleton));
      expect(list[3].bytes, same(images.textSkeleton));
    });
  });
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

List<int> _rgb(ui.Color color) => [
  (color.r * 255.0).round(),
  (color.g * 255.0).round(),
  (color.b * 255.0).round(),
];
