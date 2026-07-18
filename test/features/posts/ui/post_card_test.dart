import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/network/client.dart' as network_client;
import 'package:geo_social/features/posts/comments_provider.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';
import 'package:geo_social/features/posts/ui/post_card.dart';

import '../../../support/fixtures.dart';

/// Skips storage restore and HTTP — build() alone reports an already
/// authenticated user, for tests that exercise the vote/comment mechanism.
class _AuthenticatedNotifier extends AuthNotifier {
  @override
  AuthState? build() => const AuthState(accessToken: 'tok', userId: 'me');
}

/// Answers every request 200 OK — the content-detent vote buttons hit the
/// same global `dio` singleton PostActionBar's votes do (no Riverpod seam
/// exists for it yet), so a real request would hang/fail and the optimistic
/// vote would revert under the notifier's own error handling.
class _FakeHttpAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions options,
          Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async =>
      ResponseBody.fromString('{}', 200, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      });

  @override
  void close({bool force = false}) {}
}

/// The smallest possible valid PNG: a 1x1 transparent pixel. Used to give
/// [MemoryImage] real bytes to decode without touching the network.
const kTransparentPixelBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];

class _FakeCommentsApi implements CommentsApi {
  @override
  Future<List<Comment>> getComments(String postId) async => [];
  @override
  Future<String> addComment(String postId, String body) async => '';
  @override
  Future<void> deleteComment(String commentId) async {}
}

final _post = buildPost(
  id: '1',
  userId: 'u1',
  username: 'alice',
  body: 'hello world',
  lat: 51.5074,
  lng: -0.1278,
);

Post photoPost() => buildPost(
      id: '1',
      userId: 'u1',
      username: 'alice',
      body: 'hello world',
      image: media('posts/some-key.jpg'),
    );

ImageProvider fakeImage(SignedMedia _, MediaVariant _) =>
    MemoryImage(Uint8List.fromList(kTransparentPixelBytes));

PostStats _stats({String? userVote}) => PostStats(
      postId: '1',
      upvotes: 3,
      downvotes: 1,
      commentCount: 4,
      userVote: userVote,
    );

Future<ProviderContainer> _pump(
  WidgetTester tester,
  PostStats stats, {
  void Function(String userId)? onAuthorTap,
  ScrollController? scrollController,
  Post? post,
  ImageProvider Function(SignedMedia media, MediaVariant variant)? imageResolver,
  PanelDetent? detent,
  BoxFit photoFit = BoxFit.cover,
  ValueChanged<BoxFit>? onPhotoFitChanged,
  bool authenticated = false,
  double bottomSafeArea = 0,
  double? height,
}) async {
  final container = ProviderContainer(overrides: [
    commentsApiProvider.overrideWithValue(_FakeCommentsApi()),
    if (imageResolver != null)
      postImageResolverProvider.overrideWithValue(imageResolver),
    if (authenticated) authProvider.overrideWith(_AuthenticatedNotifier.new),
  ]);
  container.read(postStatsProvider((post ?? _post).id).notifier).seed(stats);
  if (detent != null) container.read(panelDetentProvider.notifier).settle(detent);
  addTearDown(container.dispose);
  final card = PostCard(
    post: post ?? _post,
    onAuthorTap: onAuthorTap,
    scrollController: scrollController,
    photoFit: photoFit,
    onPhotoFitChanged: onPhotoFitChanged,
  );
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: EdgeInsets.only(bottom: bottomSafeArea),
          ),
          child: Scaffold(
            body: height != null ? SizedBox(height: height, child: card) : card,
          ),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return container;
}

Color? _iconColor(WidgetTester tester, Key key) {
  return tester
      .widget<Icon>(find.descendant(
        of: find.byKey(key),
        matching: find.byType(Icon),
      ))
      .color;
}

void main() {
  setUpAll(() => dotenv.load(fileName: '.env'));

  group('PostCard', () {
    testWidgets('tapping author header calls onAuthorTap with post userId', (tester) async {
      String? tappedId;
      await _pump(tester, _stats(), onAuthorTap: (id) => tappedId = id);
      await tester.tap(find.byKey(const Key('author-tap-area')));
      await tester.pump();
      expect(tappedId, 'u1');
    });

    testWidgets('author-tap-area absent when onAuthorTap is null', (tester) async {
      await _pump(tester, _stats());
      expect(find.byKey(const Key('author-tap-area')), findsNothing);
    });

    testWidgets('given no vote, neither button is highlighted', (tester) async {
      await _pump(tester, _stats());
      expect(_iconColor(tester, const Key('upvote-button')), isNull);
      expect(_iconColor(tester, const Key('downvote-button')), isNull);
    });

    testWidgets('given an upvote, upvote button is highlighted', (tester) async {
      await _pump(tester, _stats(userVote: 'up'));
      expect(_iconColor(tester, const Key('upvote-button')), isNotNull);
      expect(_iconColor(tester, const Key('downvote-button')), isNull);
    });

    testWidgets('given a downvote, downvote button is highlighted', (tester) async {
      await _pump(tester, _stats(userVote: 'down'));
      expect(_iconColor(tester, const Key('downvote-button')), isNotNull);
      expect(_iconColor(tester, const Key('upvote-button')), isNull);
    });

    testWidgets('a provided scrollController attaches to the card body',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await _pump(tester, _stats(), scrollController: controller);
      expect(controller.hasClients, isTrue);
    });

    testWidgets(
        'a post with a photo renders it through postImageResolverProvider, without touching the network',
        (tester) async {
      final photoPost = buildPost(
        id: '1',
        userId: 'u1',
        username: 'alice',
        body: 'hello world',
        lat: 51.5074,
        lng: -0.1278,
        image: media('posts/some-key.jpg'),
      );

      await _pump(
        tester,
        _stats(),
        post: photoPost,
        imageResolver: (_, _) => MemoryImage(
          Uint8List.fromList(kTransparentPixelBytes),
        ),
      );

      // skipOffstage: false — see the flush-layout test below for why.
      expect(find.byType(Image, skipOffstage: false), findsOneWidget);
    });

    testWidgets(
        'a photo post renders the image flush at the top, header directly under it',
        (tester) async {
      final photoPost = buildPost(
        id: '1',
        userId: 'u1',
        username: 'alice',
        body: 'hello world',
        lat: 51.5074,
        lng: -0.1278,
        image: media('posts/some-key.jpg'),
      );

      await _pump(
        tester,
        _stats(),
        post: photoPost,
        imageResolver: (_, _) => MemoryImage(
          Uint8List.fromList(kTransparentPixelBytes),
        ),
      );

      // skipOffstage: false — a still-decoding MemoryImage lays out at zero
      // height on the frames this harness pumps, and Flutter's SliverList
      // onstage bookkeeping excludes a zero-extent leading child from the
      // default finder. The ordering this test cares about doesn't depend on
      // the decoded pixel height.
      final imageDy =
          tester.getTopLeft(find.byType(Image, skipOffstage: false)).dy;
      final headerDy = tester.getTopLeft(find.text('alice')).dy;
      expect(imageDy, lessThanOrEqualTo(headerDy));
    });

    testWidgets(
        'a text-only post reserves 56px above the header so floating chrome '
        "never sits on it", (tester) async {
      await _pump(tester, _stats());

      final headerDy = tester.getTopLeft(find.text('alice')).dy;
      expect(headerDy, greaterThanOrEqualTo(56));
    });
  });

  group('PostCard at the content detent', () {
    testWidgets(
        'hides the header, action bar, comments and the comment input',
        (tester) async {
      await _pump(
        tester,
        _stats(),
        post: photoPost(),
        imageResolver: fakeImage,
        detent: PanelDetent.content,
      );

      expect(find.text('alice'), findsNothing);
      expect(find.byKey(const Key('upvote-button')), findsNothing);
      expect(find.byKey(const Key('downvote-button')), findsNothing);
      expect(find.byType(TextField), findsNothing);
    });

    group('scroll-edge handoff (defect 1)', () {
      testWidgets(
          'a provided scrollController attaches to the card body at content too',
          (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        await _pump(tester, _stats(),
            scrollController: controller, detent: PanelDetent.content);
        expect(controller.hasClients, isTrue);
      });

      testWidgets(
          'the base layer is a ListView, not a bare Stack — drags hand off '
          'to the sheet', (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);
        expect(find.byType(ListView), findsOneWidget);
      });

      testWidgets(
          'a vertical drag on the tap area does not reveal the action bar '
          '(it is a scroll gesture, not a local tap)', (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);

        await tester.fling(
          find.byKey(const Key('content-card-tap-area')),
          const Offset(0, -300),
          1000,
        );
        await tester.pump();

        expect(find.byKey(const Key('content-action-bar')), findsNothing);
      });
    });

    group('photo fit (defects 3, 7)', () {
      testWidgets('photoFit is a controlled prop: rendered fit follows it directly',
          (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.content,
          photoFit: BoxFit.contain,
        );

        expect(
          tester.widget<Image>(find.byType(Image, skipOffstage: false)).fit,
          BoxFit.contain,
        );
      });

      testWidgets(
          'tapping the fullscreen toggle calls onPhotoFitChanged with the '
          'flipped fit rather than mutating internal state', (tester) async {
        BoxFit? notified;
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.content,
          onPhotoFitChanged: (fit) => notified = fit,
        );

        await tester.tap(find.byKey(const Key('content-fit-toggle')));
        await tester.pump();

        expect(notified, BoxFit.contain);
        expect(
          tester.widget<Image>(find.byType(Image, skipOffstage: false)).fit,
          BoxFit.cover,
        );
      });

      testWidgets('a text-only post shows no fullscreen toggle', (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);
        expect(find.byKey(const Key('content-fit-toggle')), findsNothing);
      });

      testWidgets('contain fit rides the top edge of the window', (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.content,
          photoFit: BoxFit.contain,
        );

        expect(
          tester.widget<Image>(find.byType(Image, skipOffstage: false)).alignment,
          Alignment.topCenter,
        );
      });

      testWidgets('cover fit stays centred', (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.content,
        );

        expect(
          tester.widget<Image>(find.byType(Image, skipOffstage: false)).alignment,
          Alignment.center,
        );
      });
    });

    group('theme and attribution (defect 5)', () {
      testWidgets('the window background is the theme surface colour, not black',
          (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);

        final scaffoldContext = tester.element(find.byType(Scaffold));
        final surface = Theme.of(scaffoldContext).colorScheme.surface;
        final colored = tester
            .widget<ColoredBox>(find.byKey(const Key('content-window-background')));
        expect(colored.color, surface);
        expect(colored.color, isNot(Colors.black));
      });

      testWidgets('a text-only post still renders its body text, clamped',
          (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);
        expect(find.text('hello world'), findsOneWidget);
      });

      testWidgets(
          'a text-only post body is not white-on-black — it uses the theme style',
          (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);
        final text = tester.widget<Text>(find.text('hello world'));
        expect(text.style?.color, isNot(Colors.white));
      });

      testWidgets(
          'a text-only post shows a compact attribution row above the body',
          (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);

        final attribution = find.byKey(const Key('content-text-attribution'));
        expect(attribution, findsOneWidget);
        expect(
          find.descendant(of: attribution, matching: find.text('alice')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: attribution, matching: find.byType(CircleAvatar)),
          findsOneWidget,
        );
      });

      testWidgets('a short body that fits the window has no bottom fade',
          (tester) async {
        await _pump(
          tester,
          _stats(),
          post: buildPost(id: '1', body: 'short body'),
          detent: PanelDetent.content,
          height: 400,
        );
        expect(find.byKey(const Key('content-text-fade')), findsNothing);
      });

      testWidgets('a long body that overflows the window gets a bottom fade',
          (tester) async {
        final longBody = List.generate(300, (i) => 'word$i').join(' ');
        await _pump(
          tester,
          _stats(),
          post: buildPost(id: '1', body: longBody),
          detent: PanelDetent.content,
          height: 140,
        );
        expect(find.byKey(const Key('content-text-fade')), findsOneWidget);
      });
    });

    group('safe area and overlap (defect 6)', () {
      testWidgets('the fit toggle sits above the bottom safe area', (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.content,
          bottomSafeArea: 34,
          height: 400,
        );

        final toggleBottom =
            tester.getBottomLeft(find.byKey(const Key('content-fit-toggle'))).dy;
        final windowBottom = tester.getBottomLeft(find.byType(PostCard)).dy;
        expect(toggleBottom, lessThanOrEqualTo(windowBottom - 34));
      });

      testWidgets('the revealed action bar sits above the bottom safe area',
          (tester) async {
        await _pump(
          tester,
          _stats(),
          detent: PanelDetent.content,
          bottomSafeArea: 34,
          height: 400,
        );
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        final barBottom =
            tester.getBottomLeft(find.byKey(const Key('content-action-bar'))).dy;
        final windowBottom = tester.getBottomLeft(find.byType(PostCard)).dy;
        expect(barBottom, lessThanOrEqualTo(windowBottom - 34));
      });

      testWidgets('the fit toggle never overlaps the revealed action bar',
          (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.content,
          height: 400,
        );
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        final toggleRect = tester.getRect(find.byKey(const Key('content-fit-toggle')));
        final barRect = tester.getRect(find.byKey(const Key('content-action-bar')));
        expect(toggleRect.overlaps(barRect), isFalse);
      });
    });

    group('reveal/auto-hide', () {
      testWidgets(
          'tapping the card reveals an action bar with username, score '
          'and comment count', (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);

        expect(find.byKey(const Key('content-action-bar')), findsNothing);
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        final bar = find.byKey(const Key('content-action-bar'));
        expect(bar, findsOneWidget);
        expect(find.descendant(of: bar, matching: find.text('alice')), findsOneWidget);
        // _stats(): upvotes 3, downvotes 1 → score 2; commentCount 4.
        expect(find.descendant(of: bar, matching: find.text('2')), findsOneWidget);
        expect(find.descendant(of: bar, matching: find.text('4')), findsOneWidget);
      });

      testWidgets('the action bar auto-hides after the reveal timeout',
          (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();
        expect(find.byKey(const Key('content-action-bar')), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
        expect(find.byKey(const Key('content-action-bar')), findsNothing);
      });

      testWidgets('a tap while the action bar is shown resets the timeout',
          (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump(const Duration(seconds: 2));

        // 4s since the first tap, but only 2s since the resetting one.
        expect(find.byKey(const Key('content-action-bar')), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        expect(find.byKey(const Key('content-action-bar')), findsNothing);
      });

      testWidgets(
          'tapping the fullscreen toggle does not also reveal the action bar',
          (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.content,
        );

        await tester.tap(find.byKey(const Key('content-fit-toggle')));
        await tester.pump();

        expect(find.byKey(const Key('content-action-bar')), findsNothing);
      });

      testWidgets(
          'horizontal drags (paging swipes) do not reveal the action bar',
          (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);

        await tester.fling(
          find.byKey(const Key('content-card-tap-area')),
          const Offset(-300, 0),
          1000,
        );
        await tester.pump();

        expect(find.byKey(const Key('content-action-bar')), findsNothing);
      });
    });

    group('action bar is interactive (defect 8)', () {
      testWidgets(
          'has no blocking IgnorePointer — the bar is interactive now',
          (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content);
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        // ignoring: true is the one that actually blocks a tap — a harmless
        // ignoring: false instance from unrelated framework scaffolding
        // (Focus/Shortcuts, etc.) higher up the tree is not what defect 8
        // removed.
        final blockingIgnorePointer =
            find.byWidgetPredicate((w) => w is IgnorePointer && w.ignoring);
        expect(
          find.ancestor(
            of: find.byKey(const Key('content-action-bar')),
            matching: blockingIgnorePointer,
          ),
          findsNothing,
        );
      });

      testWidgets('tapping the username calls onAuthorTap with the post userId',
          (tester) async {
        String? tappedId;
        await _pump(
          tester,
          _stats(),
          detent: PanelDetent.content,
          onAuthorTap: (id) => tappedId = id,
        );
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        await tester.tap(find.byKey(const Key('content-author-tap-area')));
        await tester.pump();

        expect(tappedId, 'u1');
      });

      testWidgets('tapping upvote casts a vote using the shared vote mechanism',
          (tester) async {
        network_client.dio.httpClientAdapter = _FakeHttpAdapter();
        await _pump(tester, _stats(), detent: PanelDetent.content, authenticated: true);
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();
        // Unvoted state is white (the bar's scrim colour scheme), not the
        // unstyled null PostActionBar uses on its light background — the
        // shared mechanism is the vote call, not the icon's idle colour.
        expect(_iconColor(tester, const Key('content-upvote-button')), Colors.white);

        await tester.tap(find.byKey(const Key('content-upvote-button')));
        // Bounded, not pumpAndSettle: the reveal timer is a real 3s Timer
        // pumpAndSettle would run out — see feedback_test_hang_detection.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(_iconColor(tester, const Key('content-upvote-button')), Colors.orange);
      });

      testWidgets('tapping downvote casts a vote using the shared vote mechanism',
          (tester) async {
        network_client.dio.httpClientAdapter = _FakeHttpAdapter();
        await _pump(tester, _stats(), detent: PanelDetent.content, authenticated: true);
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        await tester.tap(find.byKey(const Key('content-downvote-button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(_iconColor(tester, const Key('content-downvote-button')), Colors.orange);
      });

      testWidgets('tapping the comment count requests the large detent',
          (tester) async {
        final container = await _pump(tester, _stats(), detent: PanelDetent.content);
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        await tester.tap(find.byKey(const Key('content-comment-count-tap-area')));
        await tester.pump();

        expect(container.read(panelDetentRequestProvider), PanelDetent.large);
      });

      testWidgets('any interaction with the bar resets the auto-hide timeout',
          (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.content, authenticated: true);
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump(const Duration(seconds: 2));

        await tester.tap(find.byKey(const Key('content-upvote-button')));
        await tester.pump(const Duration(seconds: 2));

        // 4s since the reveal, but only 2s since the bar interaction.
        expect(find.byKey(const Key('content-action-bar')), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        expect(find.byKey(const Key('content-action-bar')), findsNothing);
      });
    });
  });

  group('PostCard at large/full detents (content mode is not applied)', () {
    testWidgets(
        "renders today's full layout with no content-mode elements present",
        (tester) async {
      await _pump(
        tester,
        _stats(),
        post: photoPost(),
        imageResolver: fakeImage,
      );

      expect(find.byKey(const Key('content-fit-toggle')), findsNothing);
      expect(find.byKey(const Key('content-info-bar')), findsNothing);
      expect(find.text('alice'), findsOneWidget);
    });
  });
}
