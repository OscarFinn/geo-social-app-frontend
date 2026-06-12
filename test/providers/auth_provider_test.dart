import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/providers/sources/auth_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('authProvider', () {
    group('given no stored credentials', () {
      setUp(() => FlutterSecureStorage.setMockInitialValues({}));

      test('when the provider is built, then state is null', () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(authProvider);
        await Future<void>.delayed(Duration.zero);

        expect(container.read(authProvider), isNull);
      });
    });

    group('given stored credentials', () {
      setUp(() => FlutterSecureStorage.setMockInitialValues({
            'jwt': 'test-token',
            'user_id': 'test-user-id',
          }));

      test('when the provider is built, then state is restored', () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(authProvider);
        await Future<void>.delayed(Duration.zero);

        final state = container.read(authProvider);
        expect(state?.token, 'test-token');
        expect(state?.userId, 'test-user-id');
      });

      test('when logout is called, then state is null', () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(authProvider);
        await Future<void>.delayed(Duration.zero);
        await container.read(authProvider.notifier).logout();

        expect(container.read(authProvider), isNull);
      });
    });
  });
}
