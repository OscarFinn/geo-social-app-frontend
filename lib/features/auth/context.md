# features/auth

Authentication UI. No providers or business logic live here — auth state is owned by `core/auth/auth_provider.dart`.

## Files

| File | Role |
|---|---|
| `ui/login_screen.dart` | Login form; reads `authProvider`, navigates via `go_router`. |
| `ui/register_screen.dart` | Registration form; same pattern. |

## Invariants

- This feature owns no providers. All auth state is in `core/auth/`.
- The router (`app/router.dart`) guards routes using `isAuthenticatedProvider` derived from `core/auth/auth_provider.dart`.
