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

## In-flight

Phase 2 of the structural restructure (this move). Phase 3 moves `features/` one by one.

## Todo

- Import-boundary lint (`custom_lint` banned-imports) — deferred to fast-follow phase after all features land.

## Local invariants

- `core/` never imports from `features/`. Dependency flows one way: `features → core`.
- Pure engines (`clustering/`, `map_render/`) have no Riverpod and no native/FFI calls. Tests run without platform channels.
- `postStatsProvider` is the one sanctioned cross-feature write target — every seeder tags the call `// seam:`.

## Seams

- `postStatsProvider` (core/stats) ← seeded by `feedProvider`, `pagedPostsProvider`, `commentsProvider`, `draftsProvider`, `mePostsProvider`, `userProfileProvider`. Each seed site tagged `// seam:`.
- `engines/clustering/` and `engines/map_render/` reference `PostPoint` and `DiscoveryCell` from `lib/models/` (pre-Phase-3 location); those models move to their feature in Phase 3.
