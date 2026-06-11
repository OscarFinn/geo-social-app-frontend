import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../clustering/marker_cluster.dart';
import '../../clustering/zoom_radius.dart';
import '../../instrumentation.dart';
import '../../models/discovery_cluster.dart';
import '../../models/post.dart';
import '../../providers/clusters_provider.dart';
import '../../providers/deduped_discovery_provider.dart';
import '../../providers/feed_provider.dart';
import '../../providers/filter_provider.dart';
import '../../providers/location_provider.dart';
import '../../providers/me_posts_provider.dart';
import '../../providers/points_provider.dart';
import '../../utils/geo_utils.dart';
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

  int _currentZoomBin = 0;
  double _currentZoom = 0;

  _ActivePanel? _activePanel;
  FeedKey? _feedKey;

  bool _openCellInCardMode = false;
  bool _hasCentredOnUser = false;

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
    if (layerId == 'discovery-layer') {
      final match = ref
          .read(discoveryProvider)
          .value
          ?.where((c) => c.cellId == id)
          .firstOrNull;
      if (match != null) _showOutOfRangeSheet(match);
    }
    // markers-layer: drill-in deferred — no-op for now.
  }

  Future<void> _onStyleLoaded() async {
    final c = _controller;
    if (c == null) return;

    try {
      final empty = <String, dynamic>{
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      };

      // Discovery source added first so it renders beneath cluster markers.
      await c.addGeoJsonSource('discovery-source', empty);
      await c.addCircleLayer(
        'discovery-source',
        'discovery-layer',
        const CircleLayerProperties(
          circleRadius: 16,
          circleColor: '#888888',
        ),
      );
      await c.addSymbolLayer(
        'discovery-source',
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
      await c.addGeoJsonSource('markers-source', empty);
      await c.addCircleLayer(
        'markers-source',
        'markers-layer',
        const CircleLayerProperties(
          circleRadius: [Expressions.get, 'radius'],
          circleColor: '#111111',
        ),
      );
      await c.addSymbolLayer(
        'markers-source',
        'markers-count-layer',
        const SymbolLayerProperties(
          textField: [Expressions.get, 'count'],
          textSize: 12,
          textColor: '#ffffff',
          textIgnorePlacement: true,
          textAllowOverlap: true,
        ),
        enableInteraction: false,
      );

      // Feed markers on top of everything.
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

    final zoom = c.cameraPosition?.zoom ?? 10.0;
    final newBin = zoomBin(zoom);

    // Always track zoom for the debug overlay and create-post resolution.
    if (zoom != _currentZoom) setState(() => _currentZoom = zoom);

    // Only recompute clusters on a bin cross — pan within a bin is free.
    if (newBin != _currentZoomBin) {
      setState(() => _currentZoomBin = newBin);
      if (_activePanel == null) {
        _updateMarkers(ref.read(clustersProvider(newBin)));
      }
    }
  }

  void _recentre() {
    final position = ref.read(locationProvider).value;
    if (position == null) return;
    _controller?.animateCamera(
      CameraUpdate.newLatLng(LatLng(position.latitude, position.longitude)),
    );
  }

  // ── Map updates ────────────────────────────────────────────────────────────

  void _clearMapMarkers() {
    _updateMarkers([]);
    _updateDiscoveryMarkers([]);
  }

  Future<void> _updateMarkers(List<MarkerCluster> clusters) async {
    if (!_styleLoaded) return;
    final position = ref.read(pointsProvider).lastFetchPosition;
    final lat = position?.latitude ?? 51.5;
    final absorptionR = absorptionRadiusForBin(_currentZoomBin, lat);

    final payload = {
      'type': 'FeatureCollection',
      'features': [
        for (final c in clusters)
          _feature(
            LatLng(c.seed.lat, c.seed.lng),
            c.seed.id,
            {
              'count': c.count > 1 ? c.count.toString() : '',
              'radius': clusterMarkerRadius(
                spread: c.spread,
                absorptionRadius: absorptionR,
              ),
            },
          ),
      ],
    };
    await span('send.markers', () => _controller?.setGeoJsonSource('markers-source', payload));
  }

  Future<void> _updateDiscoveryMarkers(List<DiscoveryCluster> clusters) async {
    if (!_styleLoaded) return;
    await _controller?.setGeoJsonSource('discovery-source', {
      'type': 'FeatureCollection',
      'features': [
        for (final c in clusters)
          _feature(cellCenter(c.cellId), c.cellId, {
            'postCount': c.postCount,
            'range': discoveryCountRange(c.postCount),
          }),
      ],
    });
  }

  Future<void> _updateFeedMarkers(List<Post> posts, {String? activePostId}) async {
    if (!_styleLoaded) return;
    await _controller?.setGeoJsonSource('feed-source', {
      'type': 'FeatureCollection',
      'features': [
        for (final p in posts)
          _feature(
            LatLng(p.lat, p.lng),
            p.id,
            {'postId': p.id, 'active': p.id == activePostId},
          ),
      ],
    });
  }

  Map<String, dynamic> _feature(
    LatLng position,
    String id,
    Map<String, dynamic> properties,
  ) =>
      {
        'type': 'Feature',
        'id': id,
        'geometry': {
          'type': 'Point',
          'coordinates': [position.longitude, position.latitude],
        },
        'properties': properties,
      };

  // ── Feed panel ─────────────────────────────────────────────────────────────

  Future<void> _onCreatePost() async {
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

    ref.read(feedProvider(feedKey).notifier).prepend(post);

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
    // Restore cluster and discovery markers that were cleared when the panel opened.
    _updateMarkers(ref.read(clustersProvider(_currentZoomBin)));
    final discovery = ref.read(discoveryProvider).value;
    if (discovery != null) _updateDiscoveryMarkers(discovery);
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

    ref.listen(clustersProvider(_currentZoomBin), (_, clusters) {
      if (_activePanel == null) _updateMarkers(clusters);
    });

    ref.listen(discoveryProvider, (_, next) {
      if (_activePanel == null) next.whenData(_updateDiscoveryMarkers);
    });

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
            // TODO: replace with a loader — show map only once locationProvider has a first fix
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
                      'z${_currentZoom.toStringAsFixed(1)}  bin$_currentZoomBin',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_activePanel == null) ...[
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
