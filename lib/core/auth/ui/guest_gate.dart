import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_header.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'auth_screen.dart';

/// Panel content for [AuthGateEntry]. Rendered by map_screen's
/// DraggableScrollableSheet host at the small detent, with a scrim behind it.
class GuestGate extends ConsumerWidget {
  const GuestGate({
    super.key,
    required this.reason,
    required this.isSessionExpired,
    this.scrollController,
  });

  final String reason;
  final bool isSessionExpired;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final heading = isSessionExpired
        ? 'Session expired'
        : 'Sign up to $reason';
    final body = isSessionExpired
        ? 'Your session has expired. Please log in to continue.'
        : null;

    return PanelScaffold(
      scrollController: scrollController,
      header: PanelHeader(
        onClose: () => ref.read(panelStackProvider.notifier).pop(),
      ),
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  heading,
                  style: Theme.of(context).textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                if (body != null) ...[
                  const SizedBox(height: 8),
                  Text(body,
                      style: Theme.of(context).textTheme.bodyMedium,
                      textAlign: TextAlign.center),
                ],
                const SizedBox(height: 24),
                FilledButton(
                  key: const Key('gate-signup-button'),
                  onPressed: () => _showAuth(context, startOnLogin: isSessionExpired),
                  child: Text(isSessionExpired ? 'Log in' : 'Sign up'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  key: const Key('gate-login-link'),
                  onPressed: () => _showAuth(context, startOnLogin: true),
                  child: const Text('Already have an account? Log in'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _showAuth(BuildContext context, {required bool startOnLogin}) {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => AuthScreen(startOnLogin: startOnLogin),
      ),
    );
  }
}
