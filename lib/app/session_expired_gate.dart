import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';

/// Raises the auth gate over [child] whenever a mid-session refresh fails.
/// Wraps the route rather than living inside the screen: expiry is an
/// app-level event, and the screen it interrupts has no say in it.
class SessionExpiredGate extends ConsumerWidget {
  const SessionExpiredGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(authProvider.select((s) => s.sessionExpired), (_, expired) {
      if (!expired) return;
      ref
          .read(panelStackProvider.notifier)
          .push(
            const AuthGateEntry(reason: 'continue', isSessionExpired: true),
          );
      Future.microtask(
        () => ref.read(authProvider.notifier).clearSessionExpired(),
      );
    });
    return child;
  }
}
