import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/network/health.dart';

const _devEmail = 'user0@example.com';
const _devPassword = 'password123';

// ── Standalone screen (go_router route) ──────────────────────────────────────

class LoginScreen extends ConsumerWidget {
  const LoginScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      key: const Key('login-screen'),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: LoginForm(
            onSwitchToRegister: () {
              // Standalone screen: navigate via router.
              // Import-free: the router owns /register.
              Navigator.of(context).pushReplacementNamed('/register');
            },
          ),
        ),
      ),
    );
  }
}

// ── Reusable form body (also hosted by AuthScreen) ────────────────────────────

class LoginForm extends ConsumerStatefulWidget {
  const LoginForm({super.key, this.onSwitchToRegister});

  /// Called when the user taps the "don't have an account" link. In the
  /// standalone screen this navigates to /register; in [AuthScreen] it switches
  /// the tab.
  final VoidCallback? onSwitchToRegister;

  @override
  ConsumerState<LoginForm> createState() => _LoginFormState();
}

class _LoginFormState extends ConsumerState<LoginForm> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    // Nothing else probes health before login, so without this kick the dev
    // login gate below never sees a dbKind. Errors are swallowed: an
    // unreachable backend must not break the login screen.
    unawaited(
      ref
          .read(networkHealthProvider.notifier)
          .ensureFresh()
          .then((_) {}, onError: (_) {}),
    );
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _loading = true);
    try {
      await ref
          .read(authProvider.notifier)
          .login(_emailController.text.trim(), _passwordController.text);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Login failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _devLogin() async {
    _emailController.text = _devEmail;
    _passwordController.text = _devPassword;
    await _submit();
  }

  @override
  Widget build(BuildContext context) {
    final dbKind = ref.watch(networkHealthProvider).dbKind;
    // Unknown (null) kind stays visible — only a confirmed prod db hides the
    // button; a stray tap against prod just fails login harmlessly.
    final showDevLogin = kDebugMode && dbKind != kDbKindProd;
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            key: const Key('email-field'),
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Email'),
            validator: (value) {
              if (value == null || value.isEmpty) {
                return 'Please enter your email';
              }
              if (!RegExp(r'^[^@]+@[^@]+\.[^@]+').hasMatch(value)) {
                return 'Please enter a valid email';
              }
              return null;
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('password-field'),
            controller: _passwordController,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Password'),
            validator: (value) {
              if (value == null || value.isEmpty) {
                return 'Please enter your password';
              }
              return null;
            },
          ),
          const SizedBox(height: 24),
          ElevatedButton(
            key: const Key('login-button'),
            onPressed: _loading ? null : _submit,
            child: _loading
                ? const SizedBox(
                    height: 16,
                    width: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Login'),
          ),
          const SizedBox(height: 16),
          TextButton(
            key: const Key('register-link'),
            onPressed: widget.onSwitchToRegister,
            child: const Text("Don't have an account? Register"),
          ),
          if (showDevLogin) ...[
            const SizedBox(height: 32),
            const Divider(),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _loading ? null : _devLogin,
              child: const Text('Dev: login as user0'),
            ),
          ],
        ],
      ),
    );
  }
}
