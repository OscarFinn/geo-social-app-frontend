# profile — context

## Current state

Owns the current user's own data: profile (`meProfileProvider`), posts (`mePostsProvider`), drafts (`draftsProvider`), and soft-deleted posts (`deletedPostsProvider`). All four share a single `MeApi` seam in `me_api.dart`. Drafts and deleted posts also use `posts_api.dart` for server operations (save/restore/destroy). UI is three screens: `DraftsScreen`, `EditProfileScreen`, `RecentlyDeletedScreen`; the self-profile view lives in `features/social/ui/user_profile_screen.dart` and reads profile + posts providers cross-feature.

## In-flight

Nothing.

## Todo

- Deferred event-refactor: `friendGraph → meProfile` invalidation is done via `ref.invalidate` in social; cross-state invalidation on drafts/deleted → mePosts is also seam-tagged.

## Local invariants

- `meProfileProvider` is kept-alive (session singleton).
- `mePostsProvider` seeds `postStatsProvider` on every load.
- Drafts are soft-persisted server-side; `draftsProvider` owns the in-memory list and pushes mutations back to the server.
- `deletedPostsProvider` uses `mePostsProvider.notifier.removePost` as its seam into the post list on hard-delete.

## Seams

- **← social** `user_profile_screen.dart` reads `meProfileProvider` + `mePostsProvider` for the self-profile view; `friendGraphProvider` invalidates `meProfileProvider` on friendship change. Tagged `// seam:` in code.
- **→ posts** `draftsProvider` and `deletedPostsProvider` call into `posts_api.dart` (not yet moved); will update import during posts move.
