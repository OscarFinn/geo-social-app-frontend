# posts — context

## Current state

Owns the public post lifecycle: create, read, edit, delete, vote, paginate. Core files:

- `posts_api.dart` — HTTP functions for all `/posts/*` endpoints (discovery, points, by-ids, stats, vote, CRUD).
- `paged_posts_provider.dart` — `PagedPostsNotifier` / `pagedPostsProvider`: loads a cluster's member posts in pages of 50 via `PagedPostsApi`. Renamed from `ClusterPostsApi` / `clusterPostsProvider` during this move.
- `comments_provider.dart` — `CommentsNotifier` / `commentsProvider`: per-post comment list with optimistic add/delete.
- `pin_capture_provider.dart` — ephemeral GPS pin placement state used by create-post flow.

UI lives in `ui/`: `PostCard`, `PostList`, `PostPanel`, `CardStack`, `PostActionBar`, `PostListItem`, `EditPostSheet`, `CreatePostPanel`, `VisibilitySelector`.

## In-flight

Nothing.

## Todo

Nothing.

## Local invariants

- `PagedPostsNotifier` is `autoDispose`; state is dropped when the cluster panel closes.
- `commentsProvider` is a family keyed by post ID with optimistic mutations that roll back on error.
- `pinCaptureProvider` is kept-alive (session singleton); reset via `deactivate()` when pin flow exits.

## Seams

- **← profile** `drafts_provider.dart` and `deleted_posts_provider.dart` call into `posts_api.dart` for publish / restore / permanentDelete. Tagged `// seam:` in code.
- **← social** `user_profile_screen.dart` renders posts via `PostListItem` from this feature.
- **→ map** `posts_api.dart` is imported by `detail_points_provider`, `discovery_fetch_provider`, and `cluster_snippets_provider` in `features/map/`.
- **→ core (violation)** `post_stats_provider.dart` (in `core/stats/`) calls `posts_api.vote/removeVote/getStats` directly — a `core→features` dependency inversion. Tagged `// seam: core→posts`. Fix: abstract the vote/stats API behind an interface in core, or move the fetch logic out of core entirely.
