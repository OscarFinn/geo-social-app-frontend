import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'providers/sources/auth_provider.dart';
import 'screens/auth/login_screen.dart';
import 'screens/auth/register_screen.dart';
import 'screens/map/map_screen.dart';
import 'screens/post/create_post_screen.dart';
import 'screens/profile/drafts_screen.dart';
import 'screens/profile/edit_profile_screen.dart';
import 'screens/profile/friends_screen.dart';
import 'screens/profile/recently_deleted_screen.dart';
import 'screens/profile/user_profile_screen.dart';

// Derived read-only bool so the router and tests don't depend on AuthState directly.
final isAuthenticatedProvider = Provider<bool>((ref) => ref.watch(authProvider) != null, name: 'isAuthenticated');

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

      if (!isAuthenticated && !isOnAuth) return '/login';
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
      GoRoute(
        path: '/create',
        builder: (context, state) => const CreatePostScreen(),
      ),
      GoRoute(
        path: '/me/drafts',
        builder: (context, state) => const DraftsScreen(),
      ),
      GoRoute(
        path: '/me/recently-deleted',
        builder: (context, state) => const RecentlyDeletedScreen(),
      ),
      GoRoute(
        path: '/me/edit',
        builder: (context, state) => const EditProfileScreen(),
      ),
      GoRoute(
        path: '/friends',
        builder: (context, state) => const FriendsScreen(),
      ),
      GoRoute(
        path: '/users/:id',
        builder: (context, state) =>
            UserProfileScreen(userId: state.pathParameters['id']!),
      ),
    ],
  );
  },
  name: 'router',
);
