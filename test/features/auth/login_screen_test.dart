import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/features/auth/ui/login_screen.dart';

class _FakeAuthNotifier extends AuthNotifier {
  @override
  AuthState? build() => null; // skip storage restore
  @override
  Future<void> login(String email, String password) async {}
}

Widget buildLoginScreen() {
  return ProviderScope(
    overrides: [authProvider.overrideWith(_FakeAuthNotifier.new)],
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
  });
}
