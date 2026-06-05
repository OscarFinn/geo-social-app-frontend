import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../models/discovery_cluster.dart';
import '../../models/map_post.dart';
import '../../models/post.dart';
import '../../providers/discovery_provider.dart';
import '../../providers/feed_provider.dart';
import '../../providers/filter_provider.dart';
import '../../providers/location_provider.dart';
import '../../providers/map_posts_provider.dart';
import '../../providers/me_posts_provider.dart';
import '../../utils/h3_utils.dart';
import '../../widgets/posts/content_panel.dart';
import '../filter/filter_sheet.dart';

const _panelHeightFraction = 0.75;

enum _ActivePanel { cell, profile }

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  MapLibreMapController? _controller;
  bool _styleLoaded = false;

  MapPostsKey? _mapKey;
  DiscoveryKey? _discoveryKey;

  _ActivePanel? _activePanel;
  FeedKey? _feedKey;

  // When the cell panel is opened by creating a post, it opens straight into
  // the card view on the new post; normal cell taps open the list.
  bool _openCellInCardMode = false;

  bool _hasCentredOnUser = false;
  double _currentZoom = 0;

  // ── Map lifecycle ──────────────────────────────────────────────────────────

  void _onMapCreated(MapLibreMapController controller) {
    _controller = controller;
    controller.onFeatureTapped.add(_onFeatureTapped);
  }

  void _onFeatureTapped(
    Point<double> point,
    LatLng coords,
    String id,
    String layerId,
    dynamic annotation,
  ) {
    final mapKey = _mapKey;
    if (layerId == 'posts-layer' && mapKey != null) {
      final match = ref
          .read(mapPostsProvider(mapKey))
          .value
          ?.where((p) => p.cellId == id)
          .firstOrNull;
      if (match != null) _openFeed(match);
    } else if (layerId == 'discovery-layer') {
      final discoveryKey = _discoveryKey;
      if (discoveryKey == null) return;
      final match = ref
          .read(discoveryProvider(discoveryKey))
          .value
          ?.where((c) => c.cellId == id)
          .firstOrNull;
      if (match != null) _showOutOfRangeSheet(match);
    }
  }

  Future<void> _onStyleLoaded() async {
    final c = _controller;
    if (c == null) return;

    try {
      final empty = <String, dynamic>{
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      };

      await c.addGeoJsonSource('posts-source', empty);
      await c.addCircleLayer(
        'posts-source',
        'posts-layer',
        const CircleLayerProperties(circleRadius: 20, circleColor: '#111111'),
      );
      await c.addSymbolLayer(
        'posts-source',
        'posts-count-layer',
        const SymbolLayerProperties(
          textField: [Expressions.get, 'postCount'],
          textSize: 12,
          textColor: '#ffffff',
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        enableInteraction: false,
      );

      await c.addGeoJsonSource('discovery-source', empty);
      await c.addCircleLayer(
        'discovery-source',
        'discovery-layer',
        const CircleLayerProperties(
          circleRadius: 12,
          circleColor: '#888888',
          circleOpacity: 0.5,
        ),
      );

      await c.addGeoJsonSource('feed-source', empty);
      await c.addCircleLayer(
        'feed-source',
        'feed-layer',
        const CircleLayerProperties(circleRadius: 10, circleColor: '#111111'),
      );

      if (mounted) setState(() => _styleLoaded = true);
    } catch (e, st) {
      debugPrint('[STYLE] ERROR: $e\n$st');
    }
  }

  // ── Camera ─────────────────────────────────────────────────────────────────

  Future<void> _onCameraIdle() async {
    final c = _controller;
    if (c == null || !_styleLoaded) return;

    final bounds = await c.getVisibleRegion();
    final zoom = c.cameraPosition?.zoom ?? 10.0;
    final resolution = resolutionForZoom(zoom);
    final cells = viewportCells(bounds, resolution);
    setState(() => _currentZoom = zoom);

    final position = ref.read(locationProvider).value;
    if (position == null) return;

    final filter = ref.read(filterProvider);

    setState(() {
      _mapKey = (
        cells: cells,
        resolution: resolution,
        lat: position.latitude,
        lng: position.longitude,
        filter: filter,
      );
      _discoveryKey = (
        lat: position.latitude,
        lng: position.longitude,
        filter: filter,
      );
    });
  }

  void _recentre() {
    final position = ref.read(locationProvider).value;
    if (position == null) return;
    _controller?.animateCamera(
      CameraUpdate.newLatLng(LatLng(position.latitude, position.longitude)),
    );
  }

  // ── Taps ───────────────────────────────────────────────────────────────────

  // ── Feed ───────────────────────────────────────────────────────────────────

  void _clearMapMarkers() {
    _updateCellMarkers([]);
    _updateDiscoveryMarkers([]);
  }

  void _openFeed(MapPost mapPost) {
    final position = ref.read(locationProvider).value;
    if (position == null) return;

    setState(() {
      _activePanel = _ActivePanel.cell;
      _openCellInCardMode = false;
      _feedKey = (
        cell: mapPost.cellId,
        resolution: mapPost.resolution,
        lat: position.latitude,
        lng: position.longitude,
        filter: ref.read(filterProvider),
      );
    });

    _clearMapMarkers();

    final feedKey = _feedKey;
    if (feedKey != null) {
      _updateFeedMarkers(ref.read(feedProvider(feedKey)).posts);
    }

    final stackHeight = MediaQuery.of(context).size.height * _panelHeightFraction;
    _controller?.updateContentInsets(EdgeInsets.only(bottom: stackHeight));
    _controller?.animateCamera(CameraUpdate.newLatLng(cellCenter(mapPost.cellId)));
  }

  Future<void> _onCreatePost() async {
    // The map can't move while the create screen is pushed on top, so the
    // current zoom (hence resolution) is stable across the await.
    final resolution = resolutionForZoom(_currentZoom);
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

    // Seed the optimistic post before the panel watches the feed, so it renders
    // immediately. Refresh the aggregate markers for when the user returns.
    ref.read(feedProvider(feedKey).notifier).prepend(post);
    ref.invalidate(mapPostsProvider);

    setState(() {
      _activePanel = _ActivePanel.cell;
      _openCellInCardMode = true;
      _feedKey = feedKey;
    });

    _clearMapMarkers();
    _updateFeedMarkers(
      ref.read(feedProvider(feedKey)).posts,
      activePostId: post.id,
    );

    final stackHeight = MediaQuery.of(context).size.height * _panelHeightFraction;
    _controller?.updateContentInsets(EdgeInsets.only(bottom: stackHeight));
    _controller?.animateCamera(CameraUpdate.newLatLng(LatLng(post.lat, post.lng)));
  }

  void _closePanel() {
    setState(() => _activePanel = null);
    _controller?.updateContentInsets(EdgeInsets.zero);
    _updateFeedMarkers([]);
  }

  void _openProfile() {
    setState(() => _activePanel = _ActivePanel.profile);
    final panelHeight = MediaQuery.of(context).size.height * _panelHeightFraction;
    _controller?.updateContentInsets(EdgeInsets.only(bottom: panelHeight));
    _clearMapMarkers();
    final posts = ref.read(mePostsProvider).value;
    if (posts != null) _updateFeedMarkers(posts);
  }

  void _recentreOnUser() {
    final position = ref.read(locationProvider).value;
    if (position != null) {
      _controller?.animateCamera(
        CameraUpdate.newLatLng(LatLng(position.latitude, position.longitude)),
      );
    }
    final posts = ref.read(mePostsProvider).value ?? [];
    _updateFeedMarkers(posts);
  }

  void _onCentreOnPost(Post post) {
    _controller?.animateCamera(CameraUpdate.newLatLng(LatLng(post.lat, post.lng)));
    final posts = _activePanel == _ActivePanel.profile
        ? ref.read(mePostsProvider).value ?? []
        : _feedKey != null
            ? ref.read(feedProvider(_feedKey!)).posts
            : <Post>[];
    _updateFeedMarkers(posts, activePostId: post.id);
  }

  void _onCentreOnCell() {
    final feedKey = _feedKey;
    if (feedKey == null) return;
    _controller?.animateCamera(
      CameraUpdate.newLatLng(cellCenter(feedKey.cell)),
    );
    final posts = ref.read(feedProvider(feedKey)).posts;
    _updateFeedMarkers(posts);
  }

  // ── GeoJSON updates ────────────────────────────────────────────────────────

  Future<void> _updateCellMarkers(List<MapPost> posts) async {
    if (!_styleLoaded) return;
    await _controller?.setGeoJsonSource('posts-source', {
      'type': 'FeatureCollection',
      'features': [
        for (final p in posts)
          _point(cellCenter(p.cellId), {'cellId': p.cellId, 'postCount': p.postCount}),
      ],
    });
  }

  Future<void> _updateDiscoveryMarkers(List<DiscoveryCluster> clusters) async {
    if (!_styleLoaded) return;
    await _controller?.setGeoJsonSource('discovery-source', {
      'type': 'FeatureCollection',
      'features': [
        for (final c in clusters)
          _point(cellCenter(c.cellId), {'cellId': c.cellId, 'postCount': c.postCount}),
      ],
    });
  }

  Future<void> _updateFeedMarkers(List<Post> posts, {String? activePostId}) async {
    if (!_styleLoaded) return;
    await _controller?.setGeoJsonSource('feed-source', {
      'type': 'FeatureCollection',
      'features': [
        for (final p in posts)
          _point(
            LatLng(p.lat, p.lng),
            {'postId': p.id, 'active': p.id == activePostId},
          ),
      ],
    });
  }

  Map<String, dynamic> _point(LatLng position, Map<String, dynamic> properties) => {
        'type': 'Feature',
        'id': properties['cellId'] ?? properties['postId'],
        'geometry': {
          'type': 'Point',
          'coordinates': [position.longitude, position.latitude],
        },
        'properties': properties,
      };

  // ── Sheets ─────────────────────────────────────────────────────────────────

  void _showOutOfRangeSheet(DiscoveryCluster cluster) {
    showModalBottomSheet(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${cluster.postCount} posts here',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            const Text('Get within 500m to read them.'),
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


    final mapKey = _mapKey;
    if (mapKey != null) {
      ref.listen(mapPostsProvider(mapKey), (_, next) {
        if (_activePanel == null) next.whenData(_updateCellMarkers);
      });
    }

    final discoveryKey = _discoveryKey;
    if (discoveryKey != null) {
      ref.listen(discoveryProvider(discoveryKey), (_, next) {
        if (_activePanel == null) next.whenData(_updateDiscoveryMarkers);
      });
    }

    if (_activePanel == _ActivePanel.profile) {
      ref.listen(mePostsProvider, (_, next) {
        next.whenData(_updateFeedMarkers);
      });
    }

    final feedKey = _feedKey;
    if (feedKey != null && _activePanel == _ActivePanel.cell) {
      ref.listen(feedProvider(feedKey), (_, next) {
        _updateFeedMarkers(next.posts);
      });
    }

    final stackHeight = MediaQuery.of(context).size.height * _panelHeightFraction;

    return Scaffold(
      key: const Key('map-screen'),
      body: Stack(
        children: [
          MapLibreMap(
            styleString: styleUrl,
            initialCameraPosition: const CameraPosition(
              target: LatLng(51.5074, -0.1278),
              zoom: 12,
            ),
            myLocationEnabled: true,
            myLocationTrackingMode: MyLocationTrackingMode.none,
            trackCameraPosition: true,
            scrollGesturesEnabled: _activePanel == null,
            zoomGesturesEnabled: _activePanel == null,
            rotateGesturesEnabled: _activePanel == null,
            tiltGesturesEnabled: _activePanel == null,
            doubleClickZoomEnabled: _activePanel == null,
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
                    child: Text(
                      'z${_currentZoom.toStringAsFixed(1)}  r${resolutionForZoom(_currentZoom)}',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_activePanel == null) ...[
            // Recentre sits above the bottom FAB row, right-aligned
            Positioned(
              right: 16,
              bottom: 100 + MediaQuery.of(context).padding.bottom,
              child: FloatingActionButton.small(
                heroTag: 'recentre',
                onPressed: _recentre,
                child: const Icon(Icons.my_location),
              ),
            ),
            // Filter · Create · Profile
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
                      _onCameraIdle();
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
          if (_activePanel != null)
            Positioned(
              key: _activePanel == _ActivePanel.profile
                  ? const Key('profile-panel')
                  : null,
              left: 0,
              right: 0,
              bottom: 0,
              height: stackHeight,
              child: switch (_activePanel!) {
                _ActivePanel.cell =>
                  feedKey != null ? _buildPanel(feedKey) : const SizedBox(),
                _ActivePanel.profile => _buildProfilePanel(),
              },
            ),
        ],
      ),
    );
  }

  Widget _buildPanel(FeedKey feedKey) {
    final feedState = ref.watch(feedProvider(feedKey));

    // Posts present → always render the panel, even mid-load: this is what lets
    // an optimistically-prepended post show while the rest of the feed loads.
    // Only fall back to spinner/error when there's nothing to show yet.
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

    return ContentPanel(
      posts: feedState.posts,
      startInCardView: _openCellInCardMode,
      onDismiss: _closePanel,
      onReturnToDefault: _onCentreOnCell,
      onCentreOnPost: _onCentreOnPost,
      onPostDeleted: (postId) {
        final feedKey = _feedKey;
        if (feedKey == null) return;
        ref.read(feedProvider(feedKey).notifier).removePost(postId);
        final newTop = ref.read(feedProvider(feedKey)).posts.firstOrNull;
        final mapKey = _mapKey;
        if (mapKey != null) {
          ref.read(mapPostsProvider(mapKey).notifier).updateAfterDeletion(
            cellId: feedKey.cell,
            deletedPostId: postId,
            newTopPost: newTop,
          );
        }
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
      data: (posts) => ContentPanel(
        posts: posts,
        onDismiss: _closePanel,
        onReturnToDefault: _recentreOnUser,
        onCentreOnPost: _onCentreOnPost,
        sectionHeader: const _ProfileHeader(),
        onPostDeleted: (postId) {
          ref.read(mePostsProvider.notifier).removePost(postId);
          _updateFeedMarkers(ref.read(mePostsProvider).value ?? []);
        },
      ),
    );
  }
}

class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          const CircleAvatar(
            radius: 24,
            child: Icon(Icons.person, size: 24),
          ),
          const SizedBox(width: 12),
          const Text('me',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}
