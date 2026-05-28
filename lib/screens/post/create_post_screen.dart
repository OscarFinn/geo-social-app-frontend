import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../api/posts_api.dart';
import '../../providers/location_provider.dart';
import '../../providers/map_posts_provider.dart';

const _maxLength = 500;
const _maxPinDistanceMetres = 25.0;

// ── Step 1: location picker ────────────────────────────────────────────────

class _LocationPickerStep extends ConsumerStatefulWidget {
  const _LocationPickerStep({required this.onConfirm});

  final void Function(LatLng position) onConfirm;

  @override
  ConsumerState<_LocationPickerStep> createState() => _LocationPickerStepState();
}

class _LocationPickerStepState extends ConsumerState<_LocationPickerStep> {
  MapLibreMapController? _controller;
  bool _styleLoaded = false;

  void _confirm() {
    final target = _controller?.cameraPosition?.target;
    if (target == null) return;

    // Validate the pin hasn't been moved more than 25m from the GPS fix.
    final gpsPosition = ref.read(locationProvider).value;
    if (gpsPosition != null) {
      final distance = Geolocator.distanceBetween(
        gpsPosition.latitude,
        gpsPosition.longitude,
        target.latitude,
        target.longitude,
      );
      if (distance > _maxPinDistanceMetres) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pin must be within 25m of your location')),
        );
        return;
      }
    }

    widget.onConfirm(target);
  }

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final styleUrl = 'https://api.maptiler.com/maps/streets-v2/style.json?key=$apiKey';

    final position = ref.watch(locationProvider).value;
    final initial = position != null
        ? LatLng(position.latitude, position.longitude)
        : const LatLng(51.5074, -0.1278);

    return Scaffold(
      body: Stack(
        children: [
          MapLibreMap(
            styleString: styleUrl,
            initialCameraPosition: CameraPosition(target: initial, zoom: 18),
            myLocationEnabled: true,
            myLocationTrackingMode: MyLocationTrackingMode.none,
            trackCameraPosition: true,
            onMapCreated: (c) => _controller = c,
            onStyleLoadedCallback: () => setState(() => _styleLoaded = true),
          ),
          // Pin is a static overlay — the map moves under it, so wherever
          // it sits is always the camera centre.
          const Center(
            child: Icon(Icons.location_pin, size: 48, color: Colors.black),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 24 + MediaQuery.of(context).padding.bottom,
            child: ElevatedButton(
              onPressed: _styleLoaded ? _confirm : null,
              child: const Text('Confirm location'),
            ),
          ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 8,
            left: 8,
            child: IconButton.filledTonal(
              icon: const Icon(Icons.close),
              onPressed: () => context.pop(),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Step 2: post form ──────────────────────────────────────────────────────

// Public so it can be mounted directly in tests without the map step.
class PostFormStep extends StatefulWidget {
  const PostFormStep({
    super.key,
    required this.position,
    required this.onBack,
    required this.onSubmit,
  });

  final LatLng position;
  final VoidCallback onBack;

  // Null while a submit is in flight — disables the post button.
  final Future<void> Function(String body, LatLng position)? onSubmit;

  @override
  State<PostFormStep> createState() => _PostFormStepState();
}

class _PostFormStepState extends State<PostFormStep> {
  final _bodyController = TextEditingController();
  bool _submitting = false;

  @override
  void dispose() {
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _handleSubmit() async {
    final onSubmit = widget.onSubmit;
    if (onSubmit == null) return;
    setState(() => _submitting = true);
    await onSubmit(_bodyController.text.trim(), widget.position);
    if (mounted) setState(() => _submitting = false);
  }

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final styleUrl = 'https://api.maptiler.com/maps/streets-v2/style.json?key=$apiKey';

    final body = _bodyController.text;
    final remaining = _maxLength - body.length;
    final canPost = body.trim().isNotEmpty && !_submitting && widget.onSubmit != null;
    final mapHeight = MediaQuery.of(context).size.height * 0.35;

    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Static map showing where the post will be pinned.
          // Tapping it returns to the location picker.
          SizedBox(
            height: mapHeight,
            child: Stack(
              children: [
                MapLibreMap(
                  styleString: styleUrl,
                  initialCameraPosition: CameraPosition(
                    target: widget.position,
                    zoom: 18,
                  ),
                  zoomGesturesEnabled: false,
                  scrollGesturesEnabled: false,
                  rotateGesturesEnabled: false,
                  tiltGesturesEnabled: false,
                  doubleClickZoomEnabled: false,
                  myLocationEnabled: false,
                  onMapClick: (_, __) => widget.onBack(),
                ),
                const Center(
                  child: Icon(Icons.location_pin, size: 48, color: Colors.black),
                ),
                Positioned(
                  top: MediaQuery.of(context).padding.top + 8,
                  left: 8,
                  child: IconButton.filledTonal(
                    icon: const Icon(Icons.arrow_back),
                    onPressed: widget.onBack,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                key: const Key('body-field'),
                controller: _bodyController,
                maxLength: _maxLength,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                decoration: const InputDecoration(
                  hintText: "What's happening here?",
                  border: InputBorder.none,
                  counterText: '',
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: [
                  Text(
                    '$remaining',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: remaining < 20 ? Colors.red : null,
                        ),
                  ),
                  const Spacer(),
                  ElevatedButton(
                    key: const Key('post-button'),
                    onPressed: canPost ? _handleSubmit : null,
                    child: _submitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Post'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Orchestrator ───────────────────────────────────────────────────────────

class _CreatePostScreenState extends ConsumerState<CreatePostScreen> {
  int _step = 0;
  LatLng? _selectedPosition;
  bool _submitting = false;

  Future<void> _submit(String body, LatLng position) async {
    setState(() => _submitting = true);
    try {
      await createPost(body: body, lat: position.latitude, lng: position.longitude);
      ref.invalidate(mapPostsProvider);
      if (mounted) context.pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to post: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_step == 0) {
      return _LocationPickerStep(
        onConfirm: (position) => setState(() {
          _selectedPosition = position;
          _step = 1;
        }),
      );
    }

    return PostFormStep(
      position: _selectedPosition!,
      onBack: () => setState(() => _step = 0),
      onSubmit: _submitting ? null : _submit,
    );
  }
}

class CreatePostScreen extends ConsumerStatefulWidget {
  const CreatePostScreen({super.key});

  @override
  ConsumerState<CreatePostScreen> createState() => _CreatePostScreenState();
}
