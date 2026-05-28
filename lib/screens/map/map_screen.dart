import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../models/discovery_cluster.dart';
import '../../models/map_post.dart';
import '../../models/post.dart';
import '../../models/post_stats.dart';
import '../../providers/discovery_provider.dart';
import '../../providers/feed_provider.dart';
import '../../providers/filter_provider.dart';
import '../../providers/location_provider.dart';
import '../../providers/map_posts_provider.dart';
import '../../providers/post_stats_provider.dart';
import '../../utils/h3_utils.dart';
import '../../widgets/posts/card_stack.dart';
import '../filter/filter_sheet.dart';

const _stackHeightFraction = 0.65;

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

  bool _stackVisible = false;
  FeedKey? _feedKey;
  int _activeCardIndex = 0;
  final _stackController = CardStackController();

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

  void _openFeed(MapPost mapPost) {
    final position = ref.read(locationProvider).value;
    if (position == null) return;

    setState(() {
      _stackVisible = true;
      _activeCardIndex = 0;
      _feedKey = (
        cell: mapPost.cellId,
        resolution: mapPost.resolution,
        lat: position.latitude,
        lng: position.longitude,
        filter: ref.read(filterProvider),
      );
    });

    _updateCellMarkers([]);

    final stackHeight = MediaQuery.of(context).size.height * _stackHeightFraction;
    _controller?.updateContentInsets(EdgeInsets.only(bottom: stackHeight));
    _controller?.animateCamera(CameraUpdate.newLatLng(cellCenter(mapPost.cellId)));
  }

  void _closeStack() {
    setState(() {
      _stackVisible = false;
      _activeCardIndex = 0;
    });
    _controller?.updateContentInsets(EdgeInsets.zero);
    _updateFeedMarkers([]);

    final mapKey = _mapKey;
    if (mapKey != null) {
      final posts = ref.read(mapPostsProvider(mapKey)).value;
      if (posts != null) _updateCellMarkers(posts);
    }
  }

  void _onCardChanged(int index) {
    final feedKey = _feedKey;
    if (feedKey == null) return;
    final posts = ref.read(feedProvider(feedKey)).value?.posts;
    if (posts == null || index >= posts.length) return;

    setState(() => _activeCardIndex = index);
    final post = posts[index];
    _controller?.animateCamera(CameraUpdate.newLatLng(LatLng(post.lat, post.lng)));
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
          _point(cellCenter(c.cellId), {'postCount': c.postCount}),
      ],
    });
  }

  Future<void> _updateFeedMarkers(List<Post> posts) async {
    if (!_styleLoaded) return;
    await _controller?.setGeoJsonSource('feed-source', {
      'type': 'FeatureCollection',
      'features': [
        for (int i = 0; i < posts.length; i++)
          _point(
            LatLng(posts[i].lat, posts[i].lng),
            {'postId': posts[i].id, 'active': i == _activeCardIndex},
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
        if (!_stackVisible) next.whenData(_updateCellMarkers);
      });
    }

    final discoveryKey = _discoveryKey;
    if (discoveryKey != null) {
      ref.listen(discoveryProvider(discoveryKey), (_, next) {
        next.whenData(_updateDiscoveryMarkers);
      });
    }

    final feedKey = _feedKey;
    if (feedKey != null && _stackVisible) {
      ref.listen(feedProvider(feedKey), (_, next) {
        next.whenData((state) => _updateFeedMarkers(state.posts));
      });
    }

    final stackHeight = MediaQuery.of(context).size.height * _stackHeightFraction;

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
            scrollGesturesEnabled: !_stackVisible,
            zoomGesturesEnabled: !_stackVisible,
            rotateGesturesEnabled: !_stackVisible,
            tiltGesturesEnabled: !_stackVisible,
            doubleClickZoomEnabled: !_stackVisible,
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
          if (!_stackVisible) ...[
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
                    onPressed: () => context.push('/create'),
                    child: const Icon(Icons.add),
                  ),
                  const SizedBox(width: 16),
                  FloatingActionButton.small(
                    key: const Key('fab-profile'),
                    heroTag: 'profile',
                    onPressed: () => context.push('/profile'),
                    child: const Icon(Icons.person),
                  ),
                ],
              ),
            ),
          ],
          if (_stackVisible && feedKey != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: stackHeight,
              child: _buildStack(feedKey),
            ),
        ],
      ),
    );
  }

  Widget _buildStack(FeedKey feedKey) {
    final feedState = ref.watch(feedProvider(feedKey));
    return feedState.when(
      loading: () => const ColoredBox(
        color: Colors.white,
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (_, _) => const ColoredBox(
        color: Colors.white,
        child: Center(child: Text('Could not load posts')),
      ),
      data: (state) {
        if (state.posts.isEmpty) {
          return const ColoredBox(
            color: Colors.white,
            child: Center(child: Text('No posts in this area')),
          );
        }
        return CardStack(
          posts: state.posts,
          stats: {
            for (final p in state.posts)
              p.id: ref.watch(postStatsProvider(p.id)) ??
                  PostStats(postId: p.id, upvotes: 0, downvotes: 0, commentCount: 0),
          },
          controller: _stackController,
          onDismiss: _closeStack,
          onCardChanged: _onCardChanged,
        );
      },
    );
  }
}
