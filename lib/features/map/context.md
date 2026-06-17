# features/map

Map rendering, clustering, and discovery for the geo-social feed.

## Files

| File | Role |
|---|---|
| `detail_points_provider.dart` | Full/delta/stats fetch for posts within the readable disc (500 m). Owns `DetailPointsApi`, `DetailPointsState`, `detailPointsProvider`. |
| `cluster_index_provider.dart` | Builds a `ClusterIndex` (kd-tree projection) from the detail point set. Memoises by position identity so score refreshes don't rebuild the tree. Internal — not watched directly by UI. |
| `clusters_provider.dart` | Family provider `clustersProvider(bin)` — runs greedy clustering at a given zoom bin. Depends on `clusterIndexProvider` and `rankOrderProvider`. |
| `rank_order_provider.dart` | Derives the sort-ordered point list from `detailPointsProvider` + `filterProvider`. Feeds `clustersProvider`. |
| `last_known_position_provider.dart` | Derives the projection centre lat/lng from `clusterIndexProvider`. Used as the API coordinate for by-ids requests. |
| `cluster_snippets_provider.dart` | Async provider that fetches `Post` snippets for cluster seeds. Delta-caches by seed id; only fetches unseen ids. |
| `discovery_fetch_provider.dart` | Full/delta fetch for `DiscoveryCell` discovery clusters (coarse zoom). |
| `discovery_provider.dart` | Derives discovery clusters with readable-disc posts subtracted (dedup). |
| `map_scene_provider.dart` | Wires all map state into a single `MapScene` for the renderer. |
| `map_focus_provider.dart` | `MapFocus` state — which cluster/post is currently focused. Renamed from `FocusState`/`focusChannelProvider`. |
| `zoom_bin_provider.dart` | `ZoomBinNotifier` — current zoom bin driven by map camera events. |
| `ui/map_screen.dart` | Main map view. |
| `ui/cluster_panel.dart` | Panel that opens when a cluster is tapped; pages through `pagedPostsProvider`. |
| `ui/filter_sheet.dart` | Bottom sheet for filter controls. |

## Shared models (live in `core/models/`)

`PostPoint` and `DiscoveryCell` live in `lib/core/models/` because the core clustering engines (`greedy_clusterer`, `marker_cluster`, `feature_builders`, etc.) import them. Moving them into this feature would create a `core → features` dependency.

## Seams

- `// seam: map→posts` in `cluster_panel.dart` and `cluster_snippets_provider.dart` — these import `pagedPostsProvider` and `PostsApi` from `features/posts`. The boundary is justified: snippets are post content, not map geometry.
- `post_stats_provider.dart` (in `core/stats`) imports `features/posts/posts_api.dart` — a pre-existing `core→features` violation, deferred for a future cleanup pass.

## Known issues

- **Pin centering** — post pins on the map are not correctly centred on the user's location. Observed on simulator; likely a marker anchor offset or projection issue in `core/engines/map_render/feature_builders.dart`. Not a regression from the restructure.
- **Cluster recalc on zoom** — every zoom-level change fires `clustersProvider(newBin)`, which re-runs the greedy clusterer for the new bin. With 250k posts in the disc this can be slow and produces visible jank as the user zooms. `clusterIndexProvider` already memoises the kd-tree, but the clustering pass itself is not memoised per bin. Options: memoize results per `(bin, pointSetVersion)`, or throttle `ZoomBinNotifier` emissions so clustering only runs on zoom settle rather than every frame.

## Invariants

- `core ← features/map` only. This feature must not be imported by `core/`.
- Cross-feature: `features/social` and `features/posts` may import from this feature's public symbols. No import in the other direction.
- `clusterIndexProvider` is internal: only `clustersProvider` and `lastKnownPositionProvider` watch it.
