import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../clustering/zoom_radius.dart';
import '../../map_render/map_scene_renderer.dart';
import '../../map_render/radius_expression.dart';
import '../../map_render/map_sources.dart';
import '../../models/discovery_cell.dart';
import '../../models/post.dart';
import '../../providers/derived/clusters_provider.dart';
import '../../providers/derived/discovery_provider.dart';
import '../../providers/sources/feed_provider.dart';
import '../../providers/sources/filter_provider.dart';
import '../../providers/sources/location_provider.dart';
import '../../providers/scene/map_mode_provider.dart';
import '../../providers/scene/map_scene_provider.dart';
import '../../providers/sources/me_posts_provider.dart';
import '../../providers/sources/readable_points_provider.dart';
import '../../utils/geo_utils.dart';
import '../../utils/h3_utils.dart';
import '../../providers/scene/focus_channel_provider.dart';
import '../../providers/scene/panel_height_provider.dart';
import '../../providers/scene/panel_stack_provider.dart';
import '../../widgets/panel/cluster_panel.dart';
import '../../widgets/panel/panel_region.dart';
import '../../widgets/posts/post_panel.dart';
import '../filter/filter_sheet.dart';
import '../profile/drafts_screen.dart';
import '../profile/edit_profile_screen.dart';
import '../profile/friends_screen.dart';
import '../profile/recently_deleted_screen.dart';
import '../profile/user_search_screen.dart';
import '../profile/user_profile_screen.dart';

const _panelHeightFraction = 0.75;

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  MapLibreMapController? _controller;
  bool _styleLoaded = false;
  MapSceneRenderer? _renderer;

  final _zoomNotifier = ValueNotifier<double>(0.0);
  bool _hasCentredOnUser = false;

  // ── Panel sheet ────────────────────────────────────────────────────────────

  final _sheetController = DraggableScrollableController();

  // Last inset bottom pushed to the map — used to avoid redundant
  // updateContentInsets calls when the detent hasn't changed.
  double _lastAppliedInsetBottom = 0;

  // ── Map lifecycle ──────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _sheetController.addListener(_onSheetSizeChanged);
  }

  @override
  void dispose() {
    _sheetController.dispose();
    _zoomNotifier.dispose();
    super.dispose();
  }

  // Called every frame while the sheet is moving. Only updates state when the
  // sheet has settled at a recognised snap point.
  void _onSheetSizeChanged() {
    if (!_sheetController.isAttached) return;
    final size = _sheetController.size;
    const epsilon = 0.003;

    if (size < epsilon) {
      ref.read(panelStackProvider.notifier).collapse();
      return;
    }

    for (final h in PanelHeight.values) {
      if ((size - h.fraction).abs() < epsilon) {
        ref.read(panelHeightProvider.notifier).settle(h);
        _applyPanelInsets(h.fraction);
        break;
      }
    }
  }

  // Pushes content insets to the map. Skips the call when the bottom hasn't
  // meaningfully changed (< 1 logical pixel) to avoid redundant platform work.
  void _applyPanelInsets(double fraction) {
    final bottom = MediaQuery.of(context).size.height * fraction;
    if ((bottom - _lastAppliedInsetBottom).abs() < 1.0) return;
    _lastAppliedInsetBottom = bottom;
    _controller?.updateContentInsets(EdgeInsets.only(
      top: MediaQuery.of(context).padding.top,
      bottom: bottom,
    ));
  }

  // Builds the DraggableScrollableSheet that hosts PanelRegion. Snap points
  // and lock state are derived from the active entry's supportedHeights /
  // heightLocked properties so each panel controls its own behaviour.
  Widget _buildDraggablePanel(PanelEntry top) {
    final remembered = ref.read(panelHeightProvider);
    final initialHeight = top.heightLocked
        ? PanelHeight.large
        : (top.supportedHeights.contains(remembered)
            ? remembered
            : top.supportedHeights.last);

    // Intermediate snap points — everything in supportedHeights except the
    // largest (which is implicitly maxChildSize).
    final midSnaps = top.supportedHeights
        .where((h) => h != top.supportedHeights.last)
        .map((h) => h.fraction)
        .toList();

    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: initialHeight.fraction,
      minChildSize: top.heightLocked ? PanelHeight.large.fraction : 0.0,
      maxChildSize: PanelHeight.large.fraction,
      snap: !top.heightLocked,
      snapSizes: midSnaps,
      builder: (_, scrollController) => PanelRegion(
        scrollController: scrollController,
        builder: _panelEntry,
      ),
    );
  }

  void _onMapCreated(MapLibreMapController controller) {
    _controller = controller;
    _renderer = MapSceneRenderer(_ControllerGeoJsonSink(controller));
    controller.onFeatureTapped.add(_onFeatureTapped);
  }

  void _onFeatureTapped(
    Point<double> point,
    LatLng coords,
    String id,
    String layerId,
    dynamic annotation,
  ) {
    if (layerId == kDiscoveryLayer) {
      final match = ref
          .read(discoveryProvider)
          .value
          ?.where((c) => c.cellId == id)
          .firstOrNull;
      if (match != null) _showOutOfRangeSheet(match);
    }
    if (layerId == kClustersLayer) {
      final bin = ref.read(zoomBinProvider);
      final cluster = ref
          .read(clustersProvider(bin))
          .where((c) => c.seed.id == id)
          .firstOrNull;
      final pos = ref.read(locationProvider).value;
      if (cluster == null || pos == null) return;
      ref.read(panelStackProvider.notifier).push(
            ClusterEntry(
              seedId: cluster.seed.id,
              memberIds: cluster.memberIds,
              lat: pos.latitude,
              lng: pos.longitude,
            ),
          );
    }
  }

  Future<void> _onStyleLoaded() async {
    final c = _controller;
    if (c == null) return;

    try {
      const empty = <String, dynamic>{
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      };

      // Discovery source added first so it renders beneath cluster markers.
      await c.addGeoJsonSource(kDiscoverySource, empty);
      await c.addCircleLayer(
        kDiscoverySource,
        kDiscoveryLayer,
        const CircleLayerProperties(
          circleRadius: 16,
          circleColor: '#888888',
        ),
      );
      await c.addSymbolLayer(
        kDiscoverySource,
        'discovery-count-layer',
        const SymbolLayerProperties(
          textField: [Expressions.get, 'range'],
          textSize: 10,
          textColor: '#ffffff',
          textHaloColor: '#555555',
          textHaloWidth: 1,
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        enableInteraction: false,
      );

      // Cluster markers on top of discovery.
      // circleColor keys on the 'hl' feature property:
      //   2 = primary (current card) → accent
      //   1 = in-list              → mid-grey
      //   0 = default              → near-black
      await c.addGeoJsonSource(kClustersSource, empty);
      await c.addCircleLayer(
        kClustersSource,
        kClustersLayer,
        CircleLayerProperties(
          circleRadius: clusterRadiusExpression(),
          circleColor: [
            Expressions.match,
            [Expressions.get, 'hl'],
            2, '#E05C5C',
            1, '#666666',
            '#111111',
          ],
        ),
      );
      await c.addSymbolLayer(
        kClustersSource,
        'clusters-count-layer',
        const SymbolLayerProperties(
          textField: [Expressions.get, 'count'],
          textSize: 12,
          textColor: '#ffffff',
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        filter: ['has', 'count'],
        enableInteraction: false,
      );
      await c.addSymbolLayer(
        kClustersSource,
        'clusters-type-layer',
        const SymbolLayerProperties(
          textField: [
            Expressions.match,
            [Expressions.get, 'postType'],
            'text_only', 'T',
            'camera', 'C',
            'album', 'A',
            '',
          ],
          textSize: 12,
          textColor: '#ffffff',
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        filter: ['!', ['has', 'count']],
        enableInteraction: false,
      );

      // Feed pins on top of everything.
      await c.addGeoJsonSource(kFeedSource, empty);
      await c.addCircleLayer(
        kFeedSource,
        kFeedLayer,
        const CircleLayerProperties(circleRadius: 10, circleColor: '#111111'),
      );

      if (mounted) {
        setState(() => _styleLoaded = true);
        _renderer?.apply(ref.read(mapSceneProvider));
      }
    } catch (e, st) {
      debugPrint('[STYLE] ERROR: $e\n$st');
    }
  }

  // ── Camera ─────────────────────────────────────────────────────────────────

  Future<void> _onCameraIdle() async {
    if (_controller == null || !_styleLoaded) return;
    final zoom = _controller!.cameraPosition?.zoom ?? kInitialZoom;
    _zoomNotifier.value = zoom;
    ref.read(zoomBinProvider.notifier).update(zoomBin(zoom));
  }

  void _recentre() {
    final position = ref.read(locationProvider).value;
    if (position == null) return;
    _controller?.animateCamera(
      CameraUpdate.newLatLng(LatLng(position.latitude, position.longitude)),
    );
  }

  // ── Panel actions ──────────────────────────────────────────────────────────

  Future<void> _onCreatePost() async {
    final resolution = resolutionForZoom(_controller?.cameraPosition?.zoom ?? 12.0);
    final created = await context.push<Post>('/create');
    if (created == null || !mounted) return;
    _openCreatedPost(created, resolution);
  }

  void _openCreatedPost(Post post, int resolution) {
    final position = ref.read(locationProvider).value;
    if (position == null) return;

    final feedKey = (
      cell: cellForPoint(post.lat, post.lng, resolution),
      resolution: resolution,
      lat: position.latitude,
      lng: position.longitude,
      filter: ref.read(filterProvider),
    );

    ref.read(feedProvider(feedKey).notifier).prepend(post);
    ref.read(mapModeProvider.notifier).toCell(
          feedKey: feedKey,
          activePostId: post.id,
          openInCardMode: true,
        );

    final stackHeight = MediaQuery.of(context).size.height * _panelHeightFraction;
    _controller?.updateContentInsets(EdgeInsets.only(bottom: stackHeight));
    _controller?.animateCamera(CameraUpdate.newLatLng(LatLng(post.lat, post.lng)));
  }

  void _openProfile() {
    ref.read(mapModeProvider.notifier).toProfile();
    final panelHeight = MediaQuery.of(context).size.height * _panelHeightFraction;
    _controller?.updateContentInsets(EdgeInsets.only(bottom: panelHeight));
  }

  void _closePanel() {
    ref.read(mapModeProvider.notifier).toBrowse();
    _controller?.updateContentInsets(EdgeInsets.zero);
  }

  void _recentreOnUser() {
    final position = ref.read(locationProvider).value;
    if (position != null) {
      _controller?.animateCamera(
        CameraUpdate.newLatLng(LatLng(position.latitude, position.longitude)),
      );
    }
    ref.read(mapModeProvider.notifier).setActivePost(null);
  }

  void _onCentreOnPost(Post post) {
    _controller?.animateCamera(CameraUpdate.newLatLng(LatLng(post.lat, post.lng)));
    ref.read(mapModeProvider.notifier).setActivePost(post.id);
  }

  void _onCentreOnCell() {
    final mode = ref.read(mapModeProvider);
    if (mode is! CellPanelMode) return;
    _controller?.animateCamera(CameraUpdate.newLatLng(cellCenter(mode.feedKey.cell)));
    ref.read(mapModeProvider.notifier).setActivePost(null);
  }

  // ── Sheets ─────────────────────────────────────────────────────────────────

  void _showOutOfRangeSheet(DiscoveryCell cluster) {
    showModalBottomSheet(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${discoveryCountRange(cluster.postCount)} posts here',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text('Get within ${kReadableRadiusMetres.toStringAsFixed(0)}m to read them.'),
          ],
        ),
      ),
    );
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final styleUrl = 'https://api.maptiler.com/maps/streets-v2/style.json?key=$apiKey';
    final mode = ref.watch(mapModeProvider);
    final panelStack = ref.watch(panelStackProvider);
    final currentZoomBin = ref.watch(zoomBinProvider);

    // A panel is open if the legacy MapMode switch shows one, or the new
    // provider-driven panel stack has an entry. Both lock the map + hide FABs.
    final panelOpen = mode is! BrowseMode || panelStack.isNotEmpty;

    // One-shot first-fix camera centring.
    ref.listen(locationProvider, (_, next) {
      next.whenData((pos) {
        if (!_hasCentredOnUser && _controller != null) {
          _hasCentredOnUser = true;
          _controller!.animateCamera(
            CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 14),
          );
        }
      });
    });

    // Single scene listener — the only thing that drives map marker updates.
    ref.listen(mapSceneProvider, (_, scene) {
      if (_styleLoaded) _renderer?.apply(scene);
    });

    // Focus channel: animate camera when a panel entry centres on a post.
    ref.listen(focusChannelProvider, (_, focus) {
      if (focus.lat != null && focus.lng != null) {
        _controller?.animateCamera(
          CameraUpdate.newLatLng(LatLng(focus.lat!, focus.lng!)),
        );
      }
    });

    // Memory: when a new entry is pushed, open at the remembered height if
    // supported; otherwise fall back to the entry's largest supported height.
    ref.listen(panelStackProvider.select((s) => s.length), (prev, curr) {
      if (curr <= (prev ?? 0)) return; // pop or collapse, not a push
      final stack = ref.read(panelStackProvider);
      if (stack.isEmpty || !_sheetController.isAttached) return;
      final top = stack.last;
      if (top.heightLocked) return;
      final remembered = ref.read(panelHeightProvider);
      final target = top.supportedHeights.contains(remembered)
          ? remembered
          : top.supportedHeights.last;
      _sheetController.animateTo(
        target.fraction,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
      ref.read(panelHeightProvider.notifier).settle(target);
    });

    // Zero panel insets when the stack empties (sheet dismissed or collapsed).
    // Also applies the notch top-inset fix (Task 07d) in the same code path.
    ref.listen(panelStackProvider.select((s) => s.isEmpty), (_, isEmpty) {
      if (!isEmpty) return;
      _lastAppliedInsetBottom = 0;
      _controller?.updateContentInsets(
        EdgeInsets.only(top: MediaQuery.of(context).padding.top),
      );
    });

    final stackHeight = MediaQuery.of(context).size.height * _panelHeightFraction;

    return Scaffold(
      key: const Key('map-screen'),
      body: Stack(
        children: [
          MapLibreMap(
            styleString: styleUrl,
            minMaxZoomPreference:
                const MinMaxZoomPreference(kMinZoom, kMaxZoom),
            initialCameraPosition: const CameraPosition(
              target: LatLng(51.5074, -0.1278),
              zoom: kInitialZoom,
            ),
            myLocationEnabled: true,
            myLocationTrackingMode: MyLocationTrackingMode.none,
            trackCameraPosition: true,
            scrollGesturesEnabled: !panelOpen,
            zoomGesturesEnabled: !panelOpen,
            rotateGesturesEnabled: !panelOpen,
            tiltGesturesEnabled: !panelOpen,
            doubleClickZoomEnabled: !panelOpen,
            onMapCreated: _onMapCreated,
            onStyleLoadedCallback: _onStyleLoaded,
            onCameraIdle: _onCameraIdle,
          ),
          // TODO: remove before release
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: ValueListenableBuilder<double>(
                      valueListenable: _zoomNotifier,
                      builder: (_, zoom, _) => Text(
                        'z${zoom.toStringAsFixed(1)}  bin$currentZoomBin',
                        style: const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!panelOpen) ...[
            Positioned(
              right: 16,
              bottom: 100 + MediaQuery.of(context).padding.bottom,
              child: FloatingActionButton.small(
                heroTag: 'recentre',
                onPressed: _recentre,
                child: const Icon(Icons.my_location),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 24 + MediaQuery.of(context).padding.bottom,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  FloatingActionButton.small(
                    heroTag: 'filter',
                    onPressed: () async {
                      await showModalBottomSheet(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => const FilterSheet(),
                      );
                    },
                    child: const Icon(Icons.tune),
                  ),
                  const SizedBox(width: 16),
                  FloatingActionButton(
                    key: const Key('fab-create'),
                    heroTag: 'create',
                    onPressed: _onCreatePost,
                    child: const Icon(Icons.add),
                  ),
                  const SizedBox(width: 16),
                  FloatingActionButton.small(
                    key: const Key('fab-profile'),
                    heroTag: 'profile',
                    onPressed: _openProfile,
                    child: const Icon(Icons.person),
                  ),
                ],
              ),
            ),
          ],
          if (mode is! BrowseMode)
            Positioned(
              key: mode is ProfilePanelMode ? const Key('profile-panel') : null,
              left: 0,
              right: 0,
              bottom: 0,
              height: stackHeight,
              child: switch (mode) {
                BrowseMode() => const SizedBox(),
                CellPanelMode(:final feedKey, :final openInCardMode) =>
                  _buildCellPanel(feedKey, openInCardMode),
                ProfilePanelMode() => _buildProfilePanel(),
              },
            ),
          // Provider-driven panel surface — DraggableScrollableSheet so each
          // panel controls its own snap heights and swipe-to-dismiss steps
          // through them before exiting. Self-hides when the stack is empty.
          if (panelStack.isNotEmpty)
            Positioned.fill(
              child: _buildDraggablePanel(panelStack.last),
            ),
        ],
      ),
    );
  }

  Widget _panelEntry(BuildContext context, PanelEntry entry, ScrollController? scrollController) => switch (entry) {
        FriendsEntry() => FriendsScreen(scrollController: scrollController),
        UserSearchEntry() => UserSearchScreen(scrollController: scrollController),
        DraftsEntry() => DraftsScreen(scrollController: scrollController),
        RecentlyDeletedEntry() => RecentlyDeletedScreen(scrollController: scrollController),
        EditProfileEntry() => EditProfileScreen(scrollController: scrollController),
        UserProfileEntry(:final userId) => UserProfileScreen(userId: userId, scrollController: scrollController),
        ClusterEntry(:final memberIds, :final lat, :final lng) =>
          ClusterPanel(memberIds: memberIds, lat: lat, lng: lng),
        // Own profile is still served by the legacy ProfilePanelMode during the
        // transition; nothing pushes ProfileEntry yet.
        ProfileEntry() => const SizedBox.shrink(),
      };

  Widget _buildCellPanel(FeedKey feedKey, bool openInCardMode) {
    final feedState = ref.watch(feedProvider(feedKey));

    if (feedState.posts.isEmpty) {
      if (feedState.error != null) {
        return const ColoredBox(
          color: Colors.white,
          child: Center(child: Text('Could not load posts')),
        );
      }
      if (feedState.isInitialLoading) {
        return const ColoredBox(
          color: Colors.white,
          child: Center(child: CircularProgressIndicator()),
        );
      }
    }

    return PostPanel(
      posts: feedState.posts,
      startInCardView: openInCardMode,
      onDismiss: _closePanel,
      onReturnToDefault: _onCentreOnCell,
      onCentreOnPost: _onCentreOnPost,
      onPostDeleted: (postId) {
        ref.read(feedProvider(feedKey).notifier).removePost(postId);
      },
      onPostEdited: (post) {
        ref.read(feedProvider(feedKey).notifier).updatePost(post);
      },
    );
  }

  Widget _buildProfilePanel() {
    final meState = ref.watch(mePostsProvider);
    return meState.when(
      loading: () => const ColoredBox(
        color: Colors.white,
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (_, _) => const ColoredBox(
        color: Colors.white,
        child: Center(child: Text('Could not load posts')),
      ),
      data: (posts) => PostPanel(
        posts: posts,
        onDismiss: _closePanel,
        onReturnToDefault: _recentreOnUser,
        onCentreOnPost: _onCentreOnPost,
        sectionHeader: const _ProfileHeader(),
        onPostDeleted: (postId) {
          ref.read(mePostsProvider.notifier).removePost(postId);
        },
        onPostEdited: (post) {
          ref.read(mePostsProvider.notifier).updatePost(post);
        },
      ),
    );
  }
}

// ── Production GeoJsonSink adapter ────────────────────────────────────────────
// The untested ~3-line surface between the renderer and MapLibre.

class _ControllerGeoJsonSink implements GeoJsonSink {
  _ControllerGeoJsonSink(this._controller);
  final MapLibreMapController _controller;

  @override
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc) =>
      _controller.setGeoJsonSource(sourceId, fc);
}

class _ProfileHeader extends ConsumerWidget {
  const _ProfileHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          const CircleAvatar(
            radius: 24,
            child: Icon(Icons.person, size: 24),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Text('me',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          IconButton(
            icon: const Icon(Icons.people),
            tooltip: 'Friends',
            onPressed: () => ref
                .read(panelStackProvider.notifier)
                .push(const FriendsEntry()),
          ),
        ],
      ),
    );
  }
}
