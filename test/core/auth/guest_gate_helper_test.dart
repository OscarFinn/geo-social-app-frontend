import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';

/// Skips storage restore and HTTP; [login] drives straight to authenticated.
class _FakeAuthNotifier extends AuthNotifier {
  @override
  AuthAndSession build() => (account: null, sessionExpired: false);

  @override
  Future<void> login(String email, String password) async =>
      persistTokens('access', 'refresh', 'uid');
}

/// Pumps a bare Consumer and hands back its ref for calling [requireAuth].
Future<WidgetRef> _pumpRef(WidgetTester tester, ProviderContainer c) async {
  late WidgetRef ref;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: Consumer(
        builder: (_, r, _) {
          ref = r;
          return const SizedBox();
        },
      ),
    ),
  );
  return ref;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  ProviderContainer makeContainer() {
    final c = ProviderContainer(
      overrides: [authProvider.overrideWith(_FakeAuthNotifier.new)],
    );
    addTearDown(c.dispose);
    return c;
  }

  group('requireAuth', () {
    testWidgets('authenticated caller returns true and pushes no gate', (
      tester,
    ) async {
      final c = makeContainer();
      final ref = await _pumpRef(tester, c);
      await c.read(authProvider.notifier).login('a', 'b');

      final result = await requireAuth(ref, reason: 'vote');

      expect(result, isTrue);
      expect(c.read(panelStackProvider), isEmpty);
    });

    testWidgets('guest: pushes the gate, resolves true on auth, then pops it', (
      tester,
    ) async {
      final c = makeContainer();
      final ref = await _pumpRef(tester, c);

      final future = requireAuth(ref, reason: 'vote');
      await tester.pump();
      expect(c.read(panelStackProvider).last, isA<AuthGateEntry>());

      await c.read(authProvider.notifier).login('a', 'b');
      await tester.pump();

      expect(await future, isTrue);
      expect(c.read(panelStackProvider), isEmpty);
    });

    testWidgets('guest: dismissing the gate resolves false', (tester) async {
      final c = makeContainer();
      final ref = await _pumpRef(tester, c);

      final future = requireAuth(ref, reason: 'vote');
      await tester.pump();
      expect(c.read(panelStackProvider).last, isA<AuthGateEntry>());

      c.read(panelStackProvider.notifier).pop();
      await tester.pump();

      expect(await future, isFalse);
    });
  });
}
