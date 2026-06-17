# core — context

## Current state

Foundation zone shared by all features. May not import from `features/`. Contains:
- `auth/` — JWT token + current-user identity (`authProvider`, `AuthApi`); gates the router and backs the Dio bearer interceptor.
- `network/` — shared Dio singleton and bearer-token interceptor (`client.dart`).
- `location/` — GPS position stream (`locationProvider`); root for all distance-gated derivations.
- `filter/` — time-preset selection (`filterProvider`, `FilterState`); part of every feed key and a clustering input.
- `navigation/` — panel stack shell (`panelStackProvider`, `panelHeightProvider`, `PanelScaffold`, `PanelRegion`, `PanelHeader`); the current navigation model.
- `stats/` — shared non-content post cache (`postStatsProvider`); seeded by feed / pagedPosts / comments / drafts / mePosts / userProfile. // seam: cross-feature write, intentional.
- `engines/clustering/` — pure Dart spatial engine: projection, kd-tree, greedy clusterer, zoom/radius helpers, `MarkerCluster`. No Riverpod.
- `engines/map_render/` — pure Dart map content engine: `MapScene`, `MapSceneRenderer`, `GeoJsonSink`, feature builders, source/layer id constants, scene diff. No Riverpod.
- `models/` — kernel models shared across features: `Post`, `PostStats`, `Comment`, `PostType`, `Visibility`.
- `observability/` — profiling observer (`instrumentation.dart`).
- `utils/` — H3 helpers (`h3_utils`), geo formatting (`geo_utils`), time formatting (`time_utils`).

## Known issues

- **`post_stats_provider` violation** — `core/stats/post_stats_provider.dart` imports `features/posts/posts_api.dart` for vote/stats calls. This is a `core→features` dependency inversion; tagged `// seam: core→posts` in code. Fix: abstract the API behind a `PostStatsApi` interface in core (features inject the impl), or move the fetch calls out of core entirely.

## Todo

- Import-boundary lint (`custom_lint` banned-imports) — after all features landed.

## Local invariants

- `core/` never imports from `features/`. Dependency flows one way: `features → core`.
- Pure engines (`clustering/`, `map_render/`) have no Riverpod and no native/FFI calls. Tests run without platform channels.
- `postStatsProvider` is the one sanctioned cross-feature write target — every seeder tags the call `// seam:`.

## Seams

- `postStatsProvider` (core/stats) ← seeded by `feedProvider`, `pagedPostsProvider`, `commentsProvider`, `draftsProvider`, `mePostsProvider`, `userProfileProvider`. Each seed site tagged `// seam:`.
- `engines/clustering/` and `engines/map_render/` reference `PostPoint` and `DiscoveryCell` from `core/models/`. They were placed here (rather than `features/map/`) precisely because of this engine dependency.
