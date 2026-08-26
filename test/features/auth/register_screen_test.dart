import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/features/auth/ui/register_screen.dart';

class _FakeAuthNotifier extends AuthNotifier {
  @override
  AuthAndSession build() => (account: null, sessionExpired: false);
  @override
  Future<void> register(String username, String email, String password) async {}
}

Widget buildRegisterScreen() {
  return ProviderScope(
    overrides: [authProvider.overrideWith(_FakeAuthNotifier.new)],
    child: const MaterialApp(home: RegisterScreen()),
  );
}

void main() {
  group('RegisterScreen', () {
    group('given the register screen is shown', () {
      testWidgets('when rendered, then all fields are visible', (tester) async {
        await tester.pumpWidget(buildRegisterScreen());
        expect(find.byKey(const Key('email-field')), findsOneWidget);
        expect(find.byKey(const Key('username-field')), findsOneWidget);
        expect(find.byKey(const Key('password-field')), findsOneWidget);
        expect(find.byKey(const Key('confirm-password-field')), findsOneWidget);
      });
    });

    group('given the user submits the form', () {
      testWidgets(
        'when all fields are empty, then validation errors are shown',
        (tester) async {
          await tester.pumpWidget(buildRegisterScreen());
          await tester.tap(find.byKey(const Key('register-button')));
          await tester.pump();
          expect(find.text('Please enter your email'), findsOneWidget);
          expect(find.text('Please enter a username'), findsOneWidget);
          expect(find.text('Please enter a password'), findsOneWidget);
          expect(find.text('Please confirm your password'), findsOneWidget);
        },
      );

      testWidgets(
        'when the email is invalid, then a validation error is shown',
        (tester) async {
          await tester.pumpWidget(buildRegisterScreen());
          await tester.enterText(
            find.byKey(const Key('email-field')),
            'notanemail',
          );
          await tester.tap(find.byKey(const Key('register-button')));
          await tester.pump();
          expect(find.text('Please enter a valid email'), findsOneWidget);
        },
      );

      testWidgets(
        'when the password is under 8 characters, then a validation error is shown',
        (tester) async {
          await tester.pumpWidget(buildRegisterScreen());
          await tester.enterText(
            find.byKey(const Key('password-field')),
            'short',
          );
          await tester.tap(find.byKey(const Key('register-button')));
          await tester.pump();
          expect(
            find.text('Password must be at least 8 characters'),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'when the passwords do not match, then a validation error is shown',
        (tester) async {
          await tester.pumpWidget(buildRegisterScreen());
          await tester.enterText(
            find.byKey(const Key('password-field')),
            'password123',
          );
          await tester.enterText(
            find.byKey(const Key('confirm-password-field')),
            'different123',
          );
          await tester.tap(find.byKey(const Key('register-button')));
          await tester.pump();
          expect(find.text('Passwords do not match'), findsOneWidget);
        },
      );

      testWidgets(
        'when all fields are valid, then no validation errors are shown',
        (tester) async {
          await tester.pumpWidget(buildRegisterScreen());
          await tester.enterText(
            find.byKey(const Key('email-field')),
            'test@example.com',
          );
          await tester.enterText(
            find.byKey(const Key('username-field')),
            'testuser',
          );
          await tester.enterText(
            find.byKey(const Key('password-field')),
            'password123',
          );
          await tester.enterText(
            find.byKey(const Key('confirm-password-field')),
            'password123',
          );
          await tester.tap(find.byKey(const Key('register-button')));
          await tester.pump();
          expect(find.text('Please enter your email'), findsNothing);
          expect(find.text('Please enter a username'), findsNothing);
          expect(find.text('Please enter a password'), findsNothing);
          expect(find.text('Please confirm your password'), findsNothing);
          expect(
            find.text('Password must be at least 8 characters'),
            findsNothing,
          );
          expect(find.text('Passwords do not match'), findsNothing);
        },
      );
    });
  });
}
