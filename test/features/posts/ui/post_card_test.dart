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

/// Answers every request 200 OK — the content-mode vote buttons hit the
/// same global `dio` singleton PostActionBar's votes do (no Riverpod seam
/// exists for it yet), so a real request would hang/fail and the optimistic
/// vote would revert under the notifier's own error handling.
class _FakeHttpAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    '{}',
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

/// The smallest possible valid PNG: a 1x1 transparent pixel. Used to give
/// [MemoryImage] real bytes to decode without touching the network.
const kTransparentPixelBytes = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

class _FakeCommentsApi implements CommentsApi {
  _FakeCommentsApi([this.comments = const []]);
  final List<Comment> comments;

  @override
  Future<List<Comment>> getComments(String postId) async => comments;
  @override
  Future<String> addComment(String postId, String body) async => '';
  @override
  Future<void> deleteComment(String commentId) async {}
}

List<Comment> _manyComments(int n) => List.generate(
  n,
  (i) => Comment(
    id: 'c$i',
    postId: '1',
    userId: 'u$i',
    username: 'user$i',
    body: 'comment number $i, long enough to take up a real line of text',
    createdAt: DateTime.now().toUtc(),
  ),
);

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
  ImageProvider Function(SignedMedia media, MediaVariant variant)?
  imageResolver,
  PanelDetent? detent,
  PostDetailMode mode = PostDetailMode.content,
  ValueChanged<PostDetailMode>? onModeChanged,
  bool authenticated = false,
  double bottomSafeArea = 0,
  double? height,
  List<Comment> comments = const [],
}) async {
  final container = ProviderContainer(
    overrides: [
      commentsApiProvider.overrideWithValue(_FakeCommentsApi(comments)),
      if (imageResolver != null)
        postImageResolverProvider.overrideWithValue(imageResolver),
      if (authenticated) authProvider.overrideWith(_AuthenticatedNotifier.new),
    ],
  );
  container.read(postStatsProvider((post ?? _post).id).notifier).seed(stats);
  if (detent != null)
    container.read(panelDetentProvider.notifier).settle(detent);
  addTearDown(container.dispose);
  final card = PostCard(
    post: post ?? _post,
    onAuthorTap: onAuthorTap,
    scrollController: scrollController,
    mode: mode,
    onModeChanged: onModeChanged,
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(padding: EdgeInsets.only(bottom: bottomSafeArea)),
            child: Scaffold(
              body: height != null
                  ? SizedBox(height: height, child: card)
                  : card,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Color? _iconColor(WidgetTester tester, Key key) {
  return tester
      .widget<Icon>(
        find.descendant(of: find.byKey(key), matching: find.byType(Icon)),
      )
      .color;
}

void main() {
  setUpAll(() => dotenv.load(fileName: '.env'));

  group('PostCard', () {
    testWidgets('tapping author header calls onAuthorTap with post userId', (
      tester,
    ) async {
      String? tappedId;
      await _pump(tester, _stats(), onAuthorTap: (id) => tappedId = id);
      await tester.tap(find.byKey(const Key('author-tap-area')));
      await tester.pump();
      expect(tappedId, 'u1');
    });

    testWidgets('author-tap-area absent when onAuthorTap is null', (
      tester,
    ) async {
      await _pump(tester, _stats());
      expect(find.byKey(const Key('author-tap-area')), findsNothing);
    });

    testWidgets('given no vote, neither button is highlighted', (tester) async {
      await _pump(tester, _stats());
      expect(_iconColor(tester, const Key('upvote-button')), isNull);
      expect(_iconColor(tester, const Key('downvote-button')), isNull);
    });

    testWidgets('given an upvote, upvote button is highlighted', (
      tester,
    ) async {
      await _pump(tester, _stats(userVote: 'up'));
      expect(_iconColor(tester, const Key('upvote-button')), isNotNull);
      expect(_iconColor(tester, const Key('downvote-button')), isNull);
    });

    testWidgets('given a downvote, downvote button is highlighted', (
      tester,
    ) async {
      await _pump(tester, _stats(userVote: 'down'));
      expect(_iconColor(tester, const Key('downvote-button')), isNotNull);
      expect(_iconColor(tester, const Key('upvote-button')), isNull);
    });

    testWidgets('a provided scrollController attaches to the card body', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await _pump(tester, _stats(), scrollController: controller);
      expect(controller.hasClients, isTrue);
    });

    testWidgets(
      'a post with a photo renders it through postImageResolverProvider, without touching the network',
      (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
        );

        // skipOffstage: false — see the flush-layout test below for why.
        expect(find.byType(Image, skipOffstage: false), findsOneWidget);
      },
    );

    testWidgets(
      'a photo post renders the image flush at the top, header directly under it',
      (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
        );

        // skipOffstage: false — a still-decoding MemoryImage lays out at zero
        // height on the frames this harness pumps, and Flutter's SliverList
        // onstage bookkeeping excludes a zero-extent leading child from the
        // default finder. The ordering this test cares about doesn't depend on
        // the decoded pixel height.
        final imageDy = tester
            .getTopLeft(find.byType(Image, skipOffstage: false))
            .dy;
        final headerDy = tester.getTopLeft(find.text('alice')).dy;
        expect(imageDy, lessThanOrEqualTo(headerDy));
      },
    );

    testWidgets(
      'a text-only post reserves 56px above the header so floating chrome '
      "never sits on it",
      (tester) async {
        await _pump(tester, _stats());

        final headerDy = tester.getTopLeft(find.text('alice')).dy;
        expect(headerDy, greaterThanOrEqualTo(56));
      },
    );
  });

  group('PostCard at medium in content mode', () {
    testWidgets(
      'hides the header, action bar, comments and the comment input',
      (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.medium,
        );

        expect(find.text('alice'), findsNothing);
        expect(find.byKey(const Key('upvote-button')), findsNothing);
        expect(find.byKey(const Key('downvote-button')), findsNothing);
        expect(find.byType(TextField), findsNothing);
      },
    );

    group('scroll-edge handoff (defect 1)', () {
      testWidgets(
        'a provided scrollController attaches to the card body at content too',
        (tester) async {
          final controller = ScrollController();
          addTearDown(controller.dispose);
          await _pump(
            tester,
            _stats(),
            scrollController: controller,
            detent: PanelDetent.medium,
          );
          expect(controller.hasClients, isTrue);
        },
      );

      testWidgets(
        'the base layer is a ListView, not a bare Stack — drags hand off '
        'to the sheet',
        (tester) async {
          await _pump(tester, _stats(), detent: PanelDetent.medium);
          expect(find.byType(ListView), findsOneWidget);
        },
      );

      testWidgets(
        'a vertical drag on the tap area does not reveal the action bar '
        '(it is a scroll gesture, not a local tap)',
        (tester) async {
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
          );

          await tester.fling(
            find.byKey(const Key('content-card-tap-area')),
            const Offset(0, -300),
            1000,
          );
          await tester.pump();

          expect(find.byKey(const Key('content-action-bar')), findsNothing);
        },
      );
    });

    group('mode toggle (photo cover-fills; toggling switches to regular)', () {
      testWidgets(
        'a photo renders cover-filled, centred — no per-user fit choice',
        (tester) async {
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
          );

          final image = tester.widget<Image>(
            find.byType(Image, skipOffstage: false),
          );
          expect(image.fit, BoxFit.cover);
          expect(image.alignment, Alignment.center);
        },
      );

      testWidgets(
        'tapping the mode toggle calls onModeChanged with regular rather '
        'than mutating internal state',
        (tester) async {
          PostDetailMode? notified;
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
            onModeChanged: (mode) => notified = mode,
          );

          await tester.tap(find.byKey(const Key('post-detail-mode-toggle')));
          await tester.pump();

          expect(notified, PostDetailMode.regular);
          // Unchanged: PostCard doesn't self-manage mode.
          expect(
            find.byKey(const Key('content-card-tap-area')),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'a text-only post also shows the mode toggle — both post types get it',
        (tester) async {
          await _pump(tester, _stats(), detent: PanelDetent.medium);
          expect(
            find.byKey(const Key('post-detail-mode-toggle')),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'tapping the toggle on a text post also requests regular mode',
        (tester) async {
          PostDetailMode? notified;
          await _pump(
            tester,
            _stats(),
            detent: PanelDetent.medium,
            onModeChanged: (mode) => notified = mode,
          );

          await tester.tap(find.byKey(const Key('post-detail-mode-toggle')));
          await tester.pump();

          expect(notified, PostDetailMode.regular);
        },
      );
    });

    group('mode toggle sits at a fixed position (defect: fix 5)', () {
      testWidgets('sits at top: 56, right: 8, sheet-relative', (tester) async {
        await _pump(tester, _stats(), detent: PanelDetent.medium, height: 400);

        final topLeft = tester.getTopLeft(
          find.byKey(const Key('post-detail-mode-toggle')),
        );
        final windowTopLeft = tester.getTopLeft(find.byType(PostCard));
        final windowTopRight = tester.getTopRight(find.byType(PostCard));
        final toggleRight = tester
            .getTopRight(find.byKey(const Key('post-detail-mode-toggle')))
            .dx;

        expect(topLeft.dy - windowTopLeft.dy, kFloatingChromeClearance);
        expect(windowTopRight.dx - toggleRight, 8);
      });

      testWidgets(
        'a photo post keeps the same toggle position across content and regular mode',
        (tester) async {
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
            mode: PostDetailMode.content,
            height: 400,
          );
          final contentPos = tester.getTopLeft(
            find.byKey(const Key('post-detail-mode-toggle')),
          );

          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
            mode: PostDetailMode.regular,
            height: 400,
          );
          final regularPos = tester.getTopLeft(
            find.byKey(const Key('post-detail-mode-toggle')),
          );

          expect(contentPos, regularPos);
        },
      );

      testWidgets(
        'a text post keeps the same toggle position across content and regular mode',
        (tester) async {
          await _pump(
            tester,
            _stats(),
            detent: PanelDetent.medium,
            mode: PostDetailMode.content,
            height: 400,
          );
          final contentPos = tester.getTopLeft(
            find.byKey(const Key('post-detail-mode-toggle')),
          );

          await _pump(
            tester,
            _stats(),
            detent: PanelDetent.medium,
            mode: PostDetailMode.regular,
            height: 400,
          );
          final regularPos = tester.getTopLeft(
            find.byKey(const Key('post-detail-mode-toggle')),
          );

          expect(contentPos, regularPos);
        },
      );

      testWidgets(
        'a photo post and a text post get the identical toggle position',
        (tester) async {
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
            height: 400,
          );
          final photoPos = tester.getTopLeft(
            find.byKey(const Key('post-detail-mode-toggle')),
          );

          await _pump(
            tester,
            _stats(),
            detent: PanelDetent.medium,
            height: 400,
          );
          final textPos = tester.getTopLeft(
            find.byKey(const Key('post-detail-mode-toggle')),
          );

          expect(photoPos, textPos);
        },
      );
    });

    group('theme and attribution (defect 5)', () {
      testWidgets(
        'the window background is the theme surface colour, not black',
        (tester) async {
          await _pump(tester, _stats(), detent: PanelDetent.medium);

          final scaffoldContext = tester.element(find.byType(Scaffold));
          final surface = Theme.of(scaffoldContext).colorScheme.surface;
          final colored = tester.widget<ColoredBox>(
            find.byKey(const Key('content-window-background')),
          );
          expect(colored.color, surface);
          expect(colored.color, isNot(Colors.black));
        },
      );

      testWidgets('a text-only post still renders its body text, clamped', (
        tester,
      ) async {
        await _pump(tester, _stats(), detent: PanelDetent.medium);
        expect(find.text('hello world'), findsOneWidget);
      });

      testWidgets(
        'a text-only post is not white-on-black — it uses the theme style',
        (tester) async {
          await _pump(tester, _stats(), detent: PanelDetent.medium);
          final text = tester.widget<Text>(find.text('hello world'));
          expect(text.style?.color, isNot(Colors.white));
        },
      );

      testWidgets(
        'a text-only post shows a compact attribution row above the body',
        (tester) async {
          await _pump(tester, _stats(), detent: PanelDetent.medium);

          final attribution = find.byKey(const Key('content-text-attribution'));
          expect(attribution, findsOneWidget);
          expect(
            find.descendant(of: attribution, matching: find.text('alice')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: attribution,
              matching: find.byType(CircleAvatar),
            ),
            findsOneWidget,
          );
        },
      );

      testWidgets('a short body that fits the window has no bottom fade', (
        tester,
      ) async {
        await _pump(
          tester,
          _stats(),
          post: buildPost(id: '1', body: 'short body'),
          detent: PanelDetent.medium,
          height: 400,
        );
        expect(find.byKey(const Key('content-text-fade')), findsNothing);
      });

      testWidgets('a long body that overflows the window gets a bottom fade', (
        tester,
      ) async {
        final longBody = List.generate(300, (i) => 'word$i').join(' ');
        await _pump(
          tester,
          _stats(),
          post: buildPost(id: '1', body: longBody),
          detent: PanelDetent.medium,
          // Tall enough to comfortably fit the fixed attribution/timestamp/
          // stats rows plus the top chrome clearance, short enough that the
          // long body itself still overflows.
          height: 260,
        );
        expect(find.byKey(const Key('content-text-fade')), findsOneWidget);
      });
    });

    group('static info block, no tap-reveal (defect: fix 2 + fix 3)', () {
      testWidgets(
        'the attribution row starts below the floating chrome, unlike the old '
        'edge-to-edge render',
        (tester) async {
          await _pump(
            tester,
            _stats(),
            detent: PanelDetent.medium,
            height: 400,
          );

          final attributionTop = tester
              .getTopLeft(find.byKey(const Key('content-text-attribution')))
              .dy;
          final windowTop = tester.getTopLeft(find.byType(PostCard)).dy;
          expect(
            attributionTop - windowTop,
            greaterThanOrEqualTo(kFloatingChromeClearance),
          );
        },
      );

      testWidgets(
        'attribution, body, timestamp and the stats row are all visible without tapping',
        (tester) async {
          await _pump(
            tester,
            _stats(),
            detent: PanelDetent.medium,
            height: 400,
          );

          expect(find.text('alice'), findsOneWidget);
          expect(find.text('hello world'), findsOneWidget);
          expect(
            find.byKey(const Key('content-text-upvote-button')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('content-text-downvote-button')),
            findsOneWidget,
          );
          // _stats(): upvotes 3, downvotes 1 → score 2; commentCount 4.
          expect(find.text('2'), findsOneWidget);
          expect(find.text('4'), findsOneWidget);
        },
      );

      testWidgets(
        'tapping the card does nothing — nothing is hidden to reveal',
        (tester) async {
          await _pump(
            tester,
            _stats(),
            detent: PanelDetent.medium,
            height: 400,
          );

          await tester.tap(find.byKey(const Key('content-card-tap-area')));
          await tester.pump(
            const Duration(seconds: 4),
          ); // past the photo auto-hide timeout

          expect(find.byKey(const Key('content-action-bar')), findsNothing);
          // Still there — nothing was ever hidden to begin with.
          expect(find.text('hello world'), findsOneWidget);
          expect(
            find.byKey(const Key('content-text-upvote-button')),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'tapping the text stats row upvote casts a vote using the shared vote mechanism',
        (tester) async {
          network_client.dio.httpClientAdapter = _FakeHttpAdapter();
          await _pump(
            tester,
            _stats(),
            detent: PanelDetent.medium,
            height: 400,
            authenticated: true,
          );
          expect(
            _iconColor(tester, const Key('content-text-upvote-button')),
            isNull,
          );

          await tester.tap(find.byKey(const Key('content-text-upvote-button')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          expect(
            _iconColor(tester, const Key('content-text-upvote-button')),
            Colors.orange,
          );
        },
      );

      testWidgets(
        'tapping the text stats row downvote casts a vote using the shared vote mechanism',
        (tester) async {
          network_client.dio.httpClientAdapter = _FakeHttpAdapter();
          await _pump(
            tester,
            _stats(),
            detent: PanelDetent.medium,
            height: 400,
            authenticated: true,
          );

          await tester.tap(
            find.byKey(const Key('content-text-downvote-button')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          expect(
            _iconColor(tester, const Key('content-text-downvote-button')),
            Colors.orange,
          );
        },
      );
    });

    group('safe area and overlap (defect 6)', () {
      testWidgets('the revealed action bar sits above the bottom safe area', (
        tester,
      ) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.medium,
          bottomSafeArea: 34,
          height: 400,
        );
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        final barBottom = tester
            .getBottomLeft(find.byKey(const Key('content-action-bar')))
            .dy;
        final windowBottom = tester.getBottomLeft(find.byType(PostCard)).dy;
        expect(barBottom, lessThanOrEqualTo(windowBottom - 34));
      });

      testWidgets('the mode toggle never overlaps the revealed action bar', (
        tester,
      ) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.medium,
          height: 400,
        );
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        final toggleRect = tester.getRect(
          find.byKey(const Key('post-detail-mode-toggle')),
        );
        final barRect = tester.getRect(
          find.byKey(const Key('content-action-bar')),
        );
        expect(toggleRect.overlaps(barRect), isFalse);
      });
    });

    group(
      'reveal/auto-hide (photo posts only — see fix 2 + fix 3 for text)',
      () {
        testWidgets(
          'tapping the card reveals an action bar with username, score '
          'and comment count',
          (tester) async {
            await _pump(
              tester,
              _stats(),
              post: photoPost(),
              imageResolver: fakeImage,
              detent: PanelDetent.medium,
            );

            expect(find.byKey(const Key('content-action-bar')), findsNothing);
            await tester.tap(find.byKey(const Key('content-card-tap-area')));
            await tester.pump();

            final bar = find.byKey(const Key('content-action-bar'));
            expect(bar, findsOneWidget);
            expect(
              find.descendant(of: bar, matching: find.text('alice')),
              findsOneWidget,
            );
            // _stats(): upvotes 3, downvotes 1 → score 2; commentCount 4.
            expect(
              find.descendant(of: bar, matching: find.text('2')),
              findsOneWidget,
            );
            expect(
              find.descendant(of: bar, matching: find.text('4')),
              findsOneWidget,
            );
          },
        );

        testWidgets('the action bar auto-hides after the reveal timeout', (
          tester,
        ) async {
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
          );
          await tester.tap(find.byKey(const Key('content-card-tap-area')));
          await tester.pump();
          expect(find.byKey(const Key('content-action-bar')), findsOneWidget);

          await tester.pump(const Duration(seconds: 4));
          expect(find.byKey(const Key('content-action-bar')), findsNothing);
        });

        testWidgets('a tap while the action bar is shown resets the timeout', (
          tester,
        ) async {
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
          );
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
          'tapping the mode toggle does not also reveal the action bar',
          (tester) async {
            await _pump(
              tester,
              _stats(),
              post: photoPost(),
              imageResolver: fakeImage,
              detent: PanelDetent.medium,
            );

            await tester.tap(find.byKey(const Key('post-detail-mode-toggle')));
            await tester.pump();

            expect(find.byKey(const Key('content-action-bar')), findsNothing);
          },
        );

        testWidgets(
          'horizontal drags (paging swipes) do not reveal the action bar',
          (tester) async {
            await _pump(
              tester,
              _stats(),
              post: photoPost(),
              imageResolver: fakeImage,
              detent: PanelDetent.medium,
            );

            await tester.fling(
              find.byKey(const Key('content-card-tap-area')),
              const Offset(-300, 0),
              1000,
            );
            await tester.pump();

            expect(find.byKey(const Key('content-action-bar')), findsNothing);
          },
        );
      },
    );

    group('action bar is interactive (defect 8) — photo posts only', () {
      testWidgets(
        'has no blocking IgnorePointer — the bar is interactive now',
        (tester) async {
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
          );
          await tester.tap(find.byKey(const Key('content-card-tap-area')));
          await tester.pump();

          final blockingIgnorePointer = find.byWidgetPredicate(
            (w) => w is IgnorePointer && w.ignoring,
          );
          expect(
            find.ancestor(
              of: find.byKey(const Key('content-action-bar')),
              matching: blockingIgnorePointer,
            ),
            findsNothing,
          );
        },
      );

      testWidgets(
        'tapping the username calls onAuthorTap with the post userId',
        (tester) async {
          String? tappedId;
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
            onAuthorTap: (id) => tappedId = id,
          );
          await tester.tap(find.byKey(const Key('content-card-tap-area')));
          await tester.pump();

          await tester.tap(find.byKey(const Key('content-author-tap-area')));
          await tester.pump();

          expect(tappedId, 'u1');
        },
      );

      testWidgets(
        'tapping upvote casts a vote using the shared vote mechanism',
        (tester) async {
          network_client.dio.httpClientAdapter = _FakeHttpAdapter();
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
            authenticated: true,
          );
          await tester.tap(find.byKey(const Key('content-card-tap-area')));
          await tester.pump();
          expect(
            _iconColor(tester, const Key('content-upvote-button')),
            Colors.white,
          );

          await tester.tap(find.byKey(const Key('content-upvote-button')));
          // Bounded, not pumpAndSettle: the reveal timer is a real 3s Timer
          // pumpAndSettle would run out — see feedback_test_hang_detection.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          expect(
            _iconColor(tester, const Key('content-upvote-button')),
            Colors.orange,
          );
        },
      );

      testWidgets(
        'tapping downvote casts a vote using the shared vote mechanism',
        (tester) async {
          network_client.dio.httpClientAdapter = _FakeHttpAdapter();
          await _pump(
            tester,
            _stats(),
            post: photoPost(),
            imageResolver: fakeImage,
            detent: PanelDetent.medium,
            authenticated: true,
          );
          await tester.tap(find.byKey(const Key('content-card-tap-area')));
          await tester.pump();

          await tester.tap(find.byKey(const Key('content-downvote-button')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          expect(
            _iconColor(tester, const Key('content-downvote-button')),
            Colors.orange,
          );
        },
      );

      testWidgets('tapping the comment count requests the large detent', (
        tester,
      ) async {
        final container = await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.medium,
        );
        await tester.tap(find.byKey(const Key('content-card-tap-area')));
        await tester.pump();

        await tester.tap(
          find.byKey(const Key('content-comment-count-tap-area')),
        );
        await tester.pump();

        expect(container.read(panelDetentRequestProvider), PanelDetent.large);
      });

      testWidgets('any interaction with the bar resets the auto-hide timeout', (
        tester,
      ) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.medium,
          authenticated: true,
        );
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

  group('PostCard at medium in regular mode (clamped whole-post layout)', () {
    testWidgets('renders header, body and action bar — the regular card', (
      tester,
    ) async {
      await _pump(
        tester,
        _stats(),
        detent: PanelDetent.medium,
        mode: PostDetailMode.regular,
      );

      expect(find.text('alice'), findsOneWidget);
      expect(find.text('hello world'), findsOneWidget);
      expect(find.byKey(const Key('upvote-button')), findsOneWidget);
      expect(find.byKey(const Key('content-card-tap-area')), findsNothing);
      expect(find.byKey(const Key('content-upvote-button')), findsNothing);
    });

    testWidgets('shows the mode toggle, switching back to content', (
      tester,
    ) async {
      PostDetailMode? notified;
      await _pump(
        tester,
        _stats(),
        detent: PanelDetent.medium,
        mode: PostDetailMode.regular,
        onModeChanged: (mode) => notified = mode,
      );

      await tester.tap(find.byKey(const Key('post-detail-mode-toggle')));
      await tester.pump();

      expect(notified, PostDetailMode.content);
    });

    testWidgets(
      'a tall photo shrinks to guarantee the footer its minimum height',
      (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
          detent: PanelDetent.medium,
          mode: PostDetailMode.regular,
          height: 300,
        );

        final image = tester.widget<Image>(
          find.byType(Image, skipOffstage: false),
        );
        // 300 total, footer guaranteed kRegularMediumFooterMinHeight — the
        // photo gets whatever's left, never more.
        expect(
          image.height,
          lessThanOrEqualTo(300 - kRegularMediumFooterMinHeight),
        );
        expect(image.alignment, Alignment.topCenter);
        expect(image.fit, BoxFit.contain);
      },
    );

    testWidgets('the photo never shrinks below its own minimum height', (
      tester,
    ) async {
      await _pump(
        tester,
        _stats(),
        post: photoPost(),
        imageResolver: fakeImage,
        detent: PanelDetent.medium,
        mode: PostDetailMode.regular,
        height: 150, // too short to fit both minimums comfortably
      );

      final image = tester.widget<Image>(
        find.byType(Image, skipOffstage: false),
      );
      expect(image.height, greaterThanOrEqualTo(kRegularMediumPhotoMinHeight));
    });

    testWidgets(
      'a long caption is ellipsis-clamped instead of pushing the photo down',
      (tester) async {
        final longBody = List.generate(200, (i) => 'word$i').join(' ');
        await _pump(
          tester,
          _stats(),
          post: buildPost(id: '1', body: longBody, image: media('posts/a.jpg')),
          imageResolver: fakeImage,
          detent: PanelDetent.medium,
          mode: PostDetailMode.regular,
          height: 300,
        );

        final bodyText = tester.widget<Text>(find.text(longBody));
        expect(bodyText.maxLines, kRegularMediumBodyMaxLines);
        expect(bodyText.overflow, TextOverflow.ellipsis);
      },
    );

    testWidgets('a text post body is also clamped at regular medium', (
      tester,
    ) async {
      final longBody = List.generate(200, (i) => 'word$i').join(' ');
      await _pump(
        tester,
        _stats(),
        post: buildPost(id: '1', body: longBody),
        detent: PanelDetent.medium,
        mode: PostDetailMode.regular,
        height: 300,
      );

      final bodyText = tester.widget<Text>(find.text(longBody));
      expect(bodyText.maxLines, kRegularMediumBodyMaxLines);
    });

    testWidgets(
      'the comment input does not show without scrolling comments into view',
      (tester) async {
        await _pump(
          tester,
          _stats(),
          detent: PanelDetent.medium,
          mode: PostDetailMode.regular,
          comments: _manyComments(20),
          // Shorter than the header/body/numbers block above the comments
          // divider, so the divider starts below the fold.
          height: 150,
        );

        expect(find.byType(TextField), findsNothing);
      },
    );
  });

  group('PostCard at large (no mode)', () {
    testWidgets(
      "renders today's full layout with no content-mode or mode-toggle elements",
      (tester) async {
        await _pump(
          tester,
          _stats(),
          post: photoPost(),
          imageResolver: fakeImage,
        );

        expect(find.byKey(const Key('post-detail-mode-toggle')), findsNothing);
        expect(find.byKey(const Key('content-fit-toggle')), findsNothing);
        expect(find.text('alice'), findsOneWidget);
      },
    );

    group(
      'comment input is comments-visibility-driven (defect: kill detent-based gating)',
      () {
        testWidgets(
          'hidden while the comments section is scrolled out of view',
          (tester) async {
            await _pump(
              tester,
              _stats(),
              comments: _manyComments(30),
              // Shorter than the header/body/numbers block above the comments
              // divider, so the divider starts below the fold.
              height: 150,
            );

            expect(find.byType(TextField), findsNothing);
          },
        );

        testWidgets(
          'appears once the comments section scrolls into the viewport',
          (tester) async {
            await _pump(
              tester,
              _stats(),
              comments: _manyComments(30),
              height: 150,
            );
            expect(find.byType(TextField), findsNothing);

            // A modest scroll that brings the comments divider just into view —
            // not all the way to the list's end, which would scroll the divider
            //'s RenderObject out of the ListView's keep-alive range entirely.
            await tester.drag(find.byType(ListView), const Offset(0, -170));
            await tester.pump();
            await tester.pump();

            expect(find.byType(TextField), findsOneWidget);
          },
        );

        testWidgets(
          'a short comment list that already fits the viewport shows the input immediately',
          (tester) async {
            await _pump(
              tester,
              _stats(),
              comments: const [],
              height:
                  2000, // tall enough that the (empty) comments section is on screen
            );

            expect(find.byType(TextField), findsOneWidget);
          },
        );

        testWidgets(
          'stays visible while the keyboard is up, even once a scroll would '
          'otherwise have carried the comments anchor out of view',
          (tester) async {
            await _pump(
              tester,
              _stats(),
              comments: _manyComments(30),
              height: 400,
            );
            expect(find.byType(TextField), findsOneWidget);

            // Raw platform inset: a resizeToAvoidBottomInset Scaffold zeroes
            // MediaQuery's copy.
            tester.view.viewInsets = const FakeViewPadding(bottom: 300);
            addTearDown(tester.view.resetViewInsets);
            await tester.pump();

            // Without the keyboard gate this drag would hide the bar.
            await tester.drag(find.byType(ListView), const Offset(0, -3000));
            await tester.pump();
            await tester.pump();

            expect(find.byType(TextField), findsOneWidget);
          },
        );
      },
    );

    group('the comment input reserves scroll clearance (defect: fix 1)', () {
      testWidgets(
        'a tight viewport still lets the empty state fully clear the input bar',
        (tester) async {
          // Measure the empty state's natural (unconstrained) bottom first,
          // then re-pump with only a little slack below it — too little for
          // the input bar to fit without the list reserving room for it.
          await _pump(tester, _stats(), comments: const []);
          final naturalBottom = tester
              .getBottomLeft(find.text('No comments yet'))
              .dy;

          await _pump(
            tester,
            _stats(),
            comments: const [],
            height: naturalBottom + 20,
          );
          expect(find.byKey(const Key('comment-input-bar')), findsOneWidget);

          // The fix makes the extra scroll room available — it doesn't
          // auto-scroll on mount, so drag to the true end before checking.
          await tester.drag(find.byType(ListView), const Offset(0, -3000));
          await tester.pump();
          await tester.pump();

          final emptyBottom = tester
              .getBottomLeft(find.text('No comments yet'))
              .dy;
          final barTop = tester
              .getTopLeft(find.byKey(const Key('comment-input-bar')))
              .dy;
          expect(emptyBottom, lessThanOrEqualTo(barTop));
        },
      );

      testWidgets(
        'scrolling to the end clears the last comment above the input bar',
        (tester) async {
          final comments = _manyComments(5);
          await _pump(tester, _stats(), comments: comments);

          await tester.drag(find.byType(ListView), const Offset(0, -300));
          await tester.pump();
          await tester.pump();
          expect(find.byKey(const Key('comment-input-bar')), findsOneWidget);

          // A single non-fling drag moves 1:1 with the pointer and clamps at
          // the true end — no ballistic settle to wait out.
          await tester.drag(find.byType(ListView), const Offset(0, -3000));
          await tester.pump();
          await tester.pump();

          final lastCommentBottom = tester
              .getBottomLeft(find.text(comments.last.body))
              .dy;
          final barTop = tester
              .getTopLeft(find.byKey(const Key('comment-input-bar')))
              .dy;
          expect(lastCommentBottom, lessThanOrEqualTo(barTop));
        },
      );
    });
  });
}
