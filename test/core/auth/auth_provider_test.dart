import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/auth/auth_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('authProvider', () {
    group('given no stored refresh token', () {
      setUp(() => FlutterSecureStorage.setMockInitialValues({}));

      test('when the provider is built, then state is null (guest)', () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(authProvider);
        await Future<void>.delayed(Duration.zero);

        expect(container.read(authProvider), isNull);
      });
    });

    group('given the user logs in', () {
      setUp(() => FlutterSecureStorage.setMockInitialValues({}));

      test('after login, state holds the user id and access token', () async {
        final container = ProviderContainer(
          overrides: [authProvider.overrideWith(_FakeAuthNotifier.new)],
        );
        addTearDown(container.dispose);

        await container.read(authProvider.notifier).login('a@b.com', 'pw');

        final s = container.read(authProvider);
        expect(s?.userId, 'fake-user-id');
        expect(s?.accessToken, 'fake-access-token');
      });
    });

    group('given an authenticated user', () {
      setUp(() => FlutterSecureStorage.setMockInitialValues({}));

      test('when logout is called, then state is null', () async {
        final container = ProviderContainer(
          overrides: [authProvider.overrideWith(_FakeAuthNotifier.new)],
        );
        addTearDown(container.dispose);

        await container.read(authProvider.notifier).login('a@b.com', 'pw');
        expect(container.read(authProvider), isNotNull);

        await container.read(authProvider.notifier).logout();
        expect(container.read(authProvider), isNull);
      });
    });

    group('sessionExpiredProvider', () {
      setUp(() => FlutterSecureStorage.setMockInitialValues({}));

      test('starts as false', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        expect(container.read(sessionExpiredProvider), isFalse);
      });

      test(
        'after markSessionExpired, auth state is null and sessionExpired is true',
        () async {
          final container = ProviderContainer(
            overrides: [authProvider.overrideWith(_FakeAuthNotifier.new)],
          );
          addTearDown(container.dispose);

          await container.read(authProvider.notifier).login('a@b.com', 'pw');
          expect(container.read(authProvider), isNotNull);

          container.read(authProvider.notifier).markSessionExpired();

          expect(container.read(authProvider), isNull);
          expect(container.read(sessionExpiredProvider), isTrue);
        },
      );
    });
  });
}

/// Skips storage restore and HTTP calls; exposes [persistTokens] so tests
/// can drive the provider into an authenticated state directly.
class _FakeAuthNotifier extends AuthNotifier {
  @override
  AuthState? build() => null;

  @override
  Future<void> login(String email, String password) async {
    await persistTokens(
      'fake-access-token',
      'fake-refresh-token',
      'fake-user-id',
    );
  }

  @override
  Future<void> logout() async {
    state = null;
  }
}
