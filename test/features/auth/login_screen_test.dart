import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/auth/ui/login_screen.dart';

class _FakeAuthNotifier extends AuthNotifier {
  @override
  AuthAndSession build() => (account: null, sessionExpired: false); // skip storage restore
  @override
  Future<void> login(String email, String password) async {}
}

/// Stands in for [NetworkHealthNotifier]: sets [dbKind] synchronously on
/// [ensureFresh] (no real probe burst) and counts calls, so tests can assert
/// both the gate's reaction to a kind and how often the screen kicks a probe.
class _FakeHealthNotifier extends NetworkHealthNotifier {
  _FakeHealthNotifier([this.dbKind]);

  final String? dbKind;
  int ensureFreshCalls = 0;

  @override
  Future<double> ensureFresh({
    Duration maxAge = const Duration(seconds: 60),
  }) async {
    ensureFreshCalls++;
    // Real bursts always await a probe before touching state; mirror that so
    // this fake never mutates a provider mid-build like the real code can't.
    await Future<void>.value();
    state = NetworkHealth(dbKind: dbKind);
    return 0.0;
  }
}

Widget buildLoginScreen({NetworkHealthNotifier? healthNotifier}) {
  return ProviderScope(
    overrides: [
      authProvider.overrideWith(_FakeAuthNotifier.new),
      networkHealthProvider.overrideWith(
        () => healthNotifier ?? _FakeHealthNotifier(),
      ),
    ],
    child: const MaterialApp(home: LoginScreen()),
  );
}

void main() {
  group('LoginScreen', () {
    group('given the login screen is shown', () {
      testWidgets(
        'when rendered, then the email and password fields are visible',
        (tester) async {
          await tester.pumpWidget(buildLoginScreen());
          expect(find.byKey(const Key('email-field')), findsOneWidget);
          expect(find.byKey(const Key('password-field')), findsOneWidget);
        },
      );

      testWidgets('when rendered, then a link to register is visible', (
        tester,
      ) async {
        await tester.pumpWidget(buildLoginScreen());
        expect(find.byKey(const Key('register-link')), findsOneWidget);
      });
    });

    group('given the user submits the form', () {
      testWidgets(
        'when both fields are empty, then validation errors are shown',
        (tester) async {
          await tester.pumpWidget(buildLoginScreen());
          await tester.tap(find.byKey(const Key('login-button')));
          await tester.pump();
          expect(find.text('Please enter your email'), findsOneWidget);
          expect(find.text('Please enter your password'), findsOneWidget);
        },
      );

      testWidgets(
        'when the email is invalid, then a validation error is shown',
        (tester) async {
          await tester.pumpWidget(buildLoginScreen());
          await tester.enterText(
            find.byKey(const Key('email-field')),
            'notanemail',
          );
          await tester.tap(find.byKey(const Key('login-button')));
          await tester.pump();
          expect(find.text('Please enter a valid email'), findsOneWidget);
        },
      );

      testWidgets(
        'when both fields are valid, then no validation errors are shown',
        (tester) async {
          await tester.pumpWidget(buildLoginScreen());
          await tester.enterText(
            find.byKey(const Key('email-field')),
            'test@example.com',
          );
          await tester.enterText(
            find.byKey(const Key('password-field')),
            'password123',
          );
          await tester.tap(find.byKey(const Key('login-button')));
          await tester.pump();
          expect(find.text('Please enter your email'), findsNothing);
          expect(find.text('Please enter your password'), findsNothing);
          expect(find.text('Please enter a valid email'), findsNothing);
        },
      );
    });

    group(
      'given the dev-login button (debug mode, satisfied under flutter test)',
      () {
        const devLoginText = 'Dev: login as user0';

        testWidgets(
          'when the server db kind is confirmed prod, then it is absent',
          (tester) async {
            await tester.pumpWidget(
              buildLoginScreen(
                healthNotifier: _FakeHealthNotifier(kDbKindProd),
              ),
            );
            await tester.pump();
            expect(find.text(devLoginText), findsNothing);
          },
        );

        testWidgets('when the server db kind is dev, then it is present', (
          tester,
        ) async {
          await tester.pumpWidget(
            buildLoginScreen(healthNotifier: _FakeHealthNotifier(kDbKindDev)),
          );
          await tester.pump();
          expect(find.text(devLoginText), findsOneWidget);
        });

        testWidgets('when the server db kind is unknown, then it is present', (
          tester,
        ) async {
          await tester.pumpWidget(buildLoginScreen());
          await tester.pump();
          expect(find.text(devLoginText), findsOneWidget);
        });

        testWidgets(
          'when the screen is shown, then it kicks off exactly one health probe',
          (tester) async {
            final fakeNotifier = _FakeHealthNotifier();
            await tester.pumpWidget(
              buildLoginScreen(healthNotifier: fakeNotifier),
            );
            await tester.pump();
            expect(fakeNotifier.ensureFreshCalls, 1);
          },
        );
      },
    );
  });
}
