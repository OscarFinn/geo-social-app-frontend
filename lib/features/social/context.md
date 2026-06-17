# social — context

## Current state

Covers friends, friend requests, user search, and per-user profile views. Core graph lives in `friendGraphProvider` (session singleton, no autoDispose) which holds friends + incoming/outgoing requests as a single `FriendGraph`. Relationship derivation is a pure projection in `relationshipProvider`. The user-profile and user-posts families (`userProfileProvider`, `userPostsProvider`) share a single `UsersApi` seam in `user_profile_provider.dart`. Search lives in `userSearchProvider`.

## In-flight

Nothing.

## Todo

- Deferred event-refactor: `friendGraph` fan-out to `detailPointsProvider` and `feed` on friendship change is invalidate-based; tracked as a future seam cleanup.
- Missing `userPosts` invalidation when friendship changes (see seam below).

## Local invariants

- `friendGraphProvider` is kept-alive (session singleton); all three request lists load in parallel on first read.
- `userPostsProvider` sorts in-range posts (≤ 500 m) before out-of-range posts, using the user's live GPS position.
- `relationshipProvider` derives from the graph — never makes a network call.

## Seams

- **→ map** `friendGraphProvider._invalidateAfterFriendshipChange()` invalidates `readablePointsProvider` (will be renamed `detailPointsProvider` during the map move). Tagged `// seam:` in code.
- **→ profile** `userProfileScreen` reads `meProfileProvider` and `mePostsProvider` for the self-profile view; `friendGraphProvider` reads `meProfileProvider` to invalidate it after friendship change.
- **→ posts** `userPostsProvider` seeds `postStatsProvider` with stats returned alongside user posts.
