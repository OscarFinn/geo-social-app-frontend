import 'package:flutter/widgets.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/main.dart';
import 'package:geo_social/models/post.dart';
import 'package:geo_social/providers/sources/me_posts_provider.dart';
import 'package:geo_social/router.dart';

class _FakeMePostsNotifier extends MePostsNotifier {
  @override
  Future<List<Post>> build() async => const [];
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });

  group('Navigation', () {
    // TODO: unskip when auth bypass is removed from router.dart
    group('given an unauthenticated user', skip: true, () {
      testWidgets(
        'when the app launches, then the login screen is shown',
        (tester) async {
          await tester.pumpWidget(
            const ProviderScope(child: GeoSocialApp()),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('login-screen')), findsOneWidget);
        },
      );

      testWidgets(
        'when the register link is tapped, then the register screen is shown',
        (tester) async {
          await tester.pumpWidget(
            const ProviderScope(child: GeoSocialApp()),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('register-link')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('register-screen')), findsOneWidget);
        },
      );

      testWidgets(
        'when on the register screen and the login link is tapped, then the login screen is shown',
        (tester) async {
          await tester.pumpWidget(
            const ProviderScope(child: GeoSocialApp()),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('register-link')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('login-link')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('login-screen')), findsOneWidget);
        },
      );
    });

    group('given an authenticated user', () {
      testWidgets(
        'when the app launches, then the map screen is shown',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                isAuthenticatedProvider.overrideWithValue(true),
              ],
              child: const GeoSocialApp(),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('map-screen')), findsOneWidget);
        },
      );

      testWidgets(
        'when the create FAB is tapped, then the create screen is shown',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                isAuthenticatedProvider.overrideWithValue(true),
              ],
              child: const GeoSocialApp(),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('fab-create')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('create-post-screen')), findsOneWidget);
        },
      );

      testWidgets(
        'when the profile FAB is tapped, then the profile panel is shown',
        (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                isAuthenticatedProvider.overrideWithValue(true),
                mePostsProvider.overrideWith(_FakeMePostsNotifier.new),
              ],
              child: const GeoSocialApp(),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('fab-profile')));
          await tester.pump();
          expect(find.byKey(const Key('profile-panel')), findsOneWidget);
        },
      );
    });
  });
}
