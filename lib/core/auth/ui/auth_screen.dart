import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/features/auth/ui/login_screen.dart';
import 'package:geo_social/features/auth/ui/register_screen.dart';

enum _AuthTab { register, login }

/// Fullscreen auth step: sign-up led, with a tab toggle to switch to login.
/// Shown via [Navigator.push] (root navigator) so the map and any pending
/// panel remain alive underneath. Auto-dismisses when [authProvider] goes
/// non-null, allowing the caller to replay the pending action.
class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key, this.startOnLogin = false});

  /// When true (session-expired path), open on the log-in tab instead of sign-up.
  final bool startOnLogin;

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  late _AuthTab _tab;

  @override
  void initState() {
    super.initState();
    _tab = widget.startOnLogin ? _AuthTab.login : _AuthTab.register;
  }

  @override
  Widget build(BuildContext context) {
    // Auto-dismiss the moment authentication succeeds so the pending action
    // can replay without any extra tap.
    ref.listen(authProvider, (_, next) {
      if (next != null && context.mounted) Navigator.of(context).pop();
    });

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(_tab == _AuthTab.register ? 'Create account' : 'Log in'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: _tab == _AuthTab.register
              ? RegisterForm(
                  onSwitchToLogin: () => setState(() => _tab = _AuthTab.login),
                )
              : LoginForm(
                  onSwitchToRegister: () =>
                      setState(() => _tab = _AuthTab.register),
                ),
        ),
      ),
    );
  }
}
