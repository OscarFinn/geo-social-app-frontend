import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';

/// Returns `true` if the caller may proceed (already authenticated, or
/// the user signed up/logged in through the gate). Returns `false` if the
/// user dismissed the gate without authenticating.
///
/// For guests: pushes [AuthGateEntry] onto [panelStackProvider] and resolves
/// when the auth state transitions to authenticated (true) or the gate is
/// dismissed without auth (false). Keying off the state transition rather than
/// a specific login call makes replay method-agnostic.
Future<bool> requireAuth(WidgetRef ref, {required String reason}) async {
  if (ref.read(authProvider).account != null) return true;

  final completer = Completer<bool>();

  // Resolve true when auth state goes non-null.
  final authSub = ref.listenManual(authProvider.select((s) => s.account), (
    _,
    next,
  ) {
    if (next != null && !completer.isCompleted) completer.complete(true);
  });

  ref.read(panelStackProvider.notifier).push(AuthGateEntry(reason: reason));

  // Resolve false when the gate leaves the top of the stack without auth.
  final stackSub = ref.listenManual(panelStackProvider, (prev, curr) {
    final wasGateTop = prev?.isNotEmpty == true && prev!.last is AuthGateEntry;
    final gateGone = curr.isEmpty || curr.last is! AuthGateEntry;
    if (wasGateTop && gateGone && !completer.isCompleted) {
      completer.complete(false);
    }
  });

  final result = await completer.future;
  authSub.close();
  stackSub.close();

  // Auth succeeded — pop the gate so the caller's surface is revealed.
  if (result) {
    final stack = ref.read(panelStackProvider);
    if (stack.isNotEmpty && stack.last is AuthGateEntry) {
      ref.read(panelStackProvider.notifier).pop();
    }
  }

  return result;
}
