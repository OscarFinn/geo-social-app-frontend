import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';
import 'package:geo_social/features/posts/ui/post_list_item.dart';

import '../../../support/fixtures.dart';

final _post = buildPost(userId: 'u1', username: 'alice');
final _photoPost = buildPost(
  id: 'p-photo',
  userId: 'u1',
  username: 'alice',
  image: media('posts/some-key.jpg'),
);

/// The smallest possible valid PNG: a 1x1 transparent pixel — real bytes for
/// [MemoryImage] to decode without touching the network.
const _kTransparentPixelBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, //
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, //
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, //
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, //
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, //
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, //
  0x42, 0x60, 0x82, //
];

ImageProvider _fakeImage(SignedMedia media, MediaVariant variant) =>
    MemoryImage(Uint8List.fromList(_kTransparentPixelBytes));

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  dynamic post,
  VoidCallback? onTap,
  void Function(String userId)? onAuthorTap,
  PanelUxPolicy policy = const PanelUxPolicy(),
  String? focalPostId,
  Size surfaceSize = const Size(400, 800),
}) async {
  tester.view.physicalSize = surfaceSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      postImageResolverProvider.overrideWithValue(_fakeImage),
      panelUxPolicyProvider.overrideWithValue(policy),
    ],
  );
  addTearDown(container.dispose);
  if (focalPostId != null) {
    container.read(focalPostProvider.notifier).publish(focalPostId);
  }

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: PostListItem(
            post: post ?? _post,
            onTap: onTap ?? () {},
            onAuthorTap: onAuthorTap,
          ),
        ),
      ),
    ),
  );
  return container;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('tapping author area calls onAuthorTap with post userId', (
    tester,
  ) async {
    String? tappedId;
    bool itemTapped = false;
    await _pump(
      tester,
      onTap: () => itemTapped = true,
      onAuthorTap: (id) => tappedId = id,
    );

    await tester.tap(find.byKey(const Key('author-tap-area')));
    await tester.pump();

    expect(tappedId, 'u1');
    expect(itemTapped, isFalse);
  });

  testWidgets('tapping body text calls onTap not onAuthorTap', (tester) async {
    bool authorTapped = false;
    bool itemTapped = false;
    await _pump(
      tester,
      onTap: () => itemTapped = true,
      onAuthorTap: (_) => authorTapped = true,
    );

    await tester.tap(find.text('body'));
    await tester.pump();

    expect(itemTapped, isTrue);
    expect(authorTapped, isFalse);
  });

  testWidgets('author-tap-area not present when onAuthorTap is null', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byKey(const Key('author-tap-area')), findsNothing);
  });

  group('inline photo', () {
    testWidgets('a text-only post renders no photo block', (tester) async {
      await _pump(tester);
      expect(find.byKey(const Key('list-photo')), findsNothing);
    });

    testWidgets('a photo post renders the photo block below the body', (
      tester,
    ) async {
      await _pump(tester, post: _photoPost);
      expect(find.byKey(const Key('list-photo')), findsOneWidget);

      final bodyBottom = tester.getBottomLeft(find.text('body')).dy;
      final photoTop = tester
          .getTopLeft(find.byKey(const Key('list-photo')))
          .dy;
      expect(photoTop, greaterThanOrEqualTo(bodyBottom));
    });

    testWidgets(
      'photo height is kListPhotoViewportFraction of the medium-detent '
      'viewport, derived from the policy and live screen height',
      (tester) async {
        const policy = PanelUxPolicy(mediumFraction: 0.6);
        const surfaceSize = Size(400, 900);
        await _pump(
          tester,
          post: _photoPost,
          policy: policy,
          surfaceSize: surfaceSize,
        );

        final expectedHeight =
            surfaceSize.height *
            policy.mediumFraction *
            kListPhotoViewportFraction;
        final size = tester.getSize(find.byKey(const Key('list-photo')));
        expect(size.height, moreOrLessEquals(expectedHeight));
      },
    );

    testWidgets(
      'a taller screen at the same policy grows the photo height by the '
      'same factor (never a fixed pixel constant)',
      (tester) async {
        const policy = PanelUxPolicy(mediumFraction: 0.5);
        const shortScreen = Size(400, 800);
        const tallScreen = Size(400, 1200);

        await _pump(
          tester,
          post: _photoPost,
          policy: policy,
          surfaceSize: shortScreen,
        );
        final shortHeight = tester
            .getSize(find.byKey(const Key('list-photo')))
            .height;

        await _pump(
          tester,
          post: _photoPost,
          policy: policy,
          surfaceSize: tallScreen,
        );
        final tallHeight = tester
            .getSize(find.byKey(const Key('list-photo')))
            .height;

        expect(
          tallHeight,
          moreOrLessEquals(
            shortHeight * (tallScreen.height / shortScreen.height),
          ),
        );
      },
    );

    testWidgets(
      'the photo block holds its full height immediately (placeholder at '
      'final size, no reflow once bytes resolve)',
      (tester) async {
        await _pump(tester, post: _photoPost);
        // Before the fake image's frame callback has necessarily settled,
        // the block is already at its final size.
        final size = tester.getSize(find.byKey(const Key('list-photo')));
        expect(size.height, greaterThan(0));

        await tester.pumpAndSettle();
        final settledSize = tester.getSize(find.byKey(const Key('list-photo')));
        expect(settledSize, size);
      },
    );
  });

  group('focal highlight', () {
    testWidgets('transparent background when this post is not focal', (
      tester,
    ) async {
      await _pump(tester, focalPostId: 'someone-else');
      final box = tester.widget<ColoredBox>(
        find.byKey(const Key('post-list-item-background')),
      );
      expect(box.color, Colors.transparent);
    });

    testWidgets('no focal post set at all: transparent background', (
      tester,
    ) async {
      await _pump(tester);
      final box = tester.widget<ColoredBox>(
        find.byKey(const Key('post-list-item-background')),
      );
      expect(box.color, Colors.transparent);
    });

    testWidgets('tinted background when this post is the focal post', (
      tester,
    ) async {
      await _pump(tester, focalPostId: _post.id);
      final box = tester.widget<ColoredBox>(
        find.byKey(const Key('post-list-item-background')),
      );
      expect(
        box.color,
        kFocalHighlightColor.withValues(alpha: kFocalHighlightOpacity),
      );
    });

    testWidgets('the tint follows the focal post as it changes', (
      tester,
    ) async {
      final container = await _pump(tester, focalPostId: _post.id);
      expect(
        tester
            .widget<ColoredBox>(
              find.byKey(const Key('post-list-item-background')),
            )
            .color,
        isNot(Colors.transparent),
      );

      container.read(focalPostProvider.notifier).publish('someone-else');
      await tester.pump();

      expect(
        tester
            .widget<ColoredBox>(
              find.byKey(const Key('post-list-item-background')),
            )
            .color,
        Colors.transparent,
      );
    });
  });
}
