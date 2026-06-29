import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/features/auth/ui/login_screen.dart';
import 'package:geo_social/features/auth/ui/register_screen.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';

class _RouterNotifier extends ChangeNotifier {
  _RouterNotifier(Ref ref) {
    ref.listen(isAuthenticatedProvider, (previous, next) => notifyListeners());
  }
}

final routerProvider = Provider<GoRouter>(
  (ref) {
    final notifier = _RouterNotifier(ref);
    ref.onDispose(notifier.dispose);

    return GoRouter(
      initialLocation: '/home',
      refreshListenable: notifier,
      redirect: (context, state) {
        final isAuthenticated = ref.read(isAuthenticatedProvider);
        final isOnAuth = state.matchedLocation == '/login' ||
            state.matchedLocation == '/register';
        // Authenticated users are bounced off the standalone auth screens
        // (they don't need them); everyone else — guests included — can reach /home.
        if (isAuthenticated && isOnAuth) return '/home';
        return null;
      },
      routes: [
        GoRoute(
          path: '/login',
          builder: (context, state) => const LoginScreen(),
        ),
        GoRoute(
          path: '/register',
          builder: (context, state) => const RegisterScreen(),
        ),
        GoRoute(
          path: '/home',
          builder: (context, state) => const MapScreen(),
        ),
      ],
    );
  },
  name: 'router',
);
