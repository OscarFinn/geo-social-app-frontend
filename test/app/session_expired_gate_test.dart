/// The gate that wraps the map route: an expiry raises the auth panel and
/// clears the flag, with nothing required of the screen underneath.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/app/session_expired_gate.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';

/// Guest from the first build — no stored-session restore, no HTTP.
class _TestAuthNotifier extends AuthNotifier {
  @override
  AuthAndSession build() => (account: null, sessionExpired: false);
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<ProviderContainer> pumpGate(WidgetTester tester) async {
    final container = ProviderContainer(
      overrides: [authProvider.overrideWith(_TestAuthNotifier.new)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SessionExpiredGate(
          child: SizedBox.shrink(key: Key('gated-child')),
        ),
      ),
    );
    return container;
  }

  testWidgets('the wrapped child renders and nothing is pushed unprompted', (
    tester,
  ) async {
    final container = await pumpGate(tester);

    expect(find.byKey(const Key('gated-child')), findsOneWidget);
    expect(container.read(panelStackProvider), isEmpty);
  });

  testWidgets('an expiry pushes the session-expired auth gate', (tester) async {
    final container = await pumpGate(tester);

    container.read(authProvider.notifier).markSessionExpired();
    await tester.pump();

    expect(
      container.read(panelStackProvider).last,
      isA<AuthGateEntry>().having(
        (e) => e.isSessionExpired,
        'isSessionExpired',
        isTrue,
      ),
    );
  });

  testWidgets('the flag is cleared once the gate is up, so a later expiry '
      'can fire again', (tester) async {
    final container = await pumpGate(tester);

    container.read(authProvider.notifier).markSessionExpired();
    await tester.pump();

    expect(container.read(authProvider).sessionExpired, isFalse);
  });
}
