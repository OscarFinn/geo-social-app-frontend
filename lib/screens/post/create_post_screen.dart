import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../api/posts_api.dart';
import '../../models/post.dart';
import '../../models/post_type.dart';
import '../../models/visibility.dart' as post_visibility;
import '../../providers/sources/auth_provider.dart';
import '../../providers/sources/location_provider.dart';
import '../../utils/geo_utils.dart';
import '../../widgets/posts/visibility_selector.dart';

const _maxLength = 500;
const _maxPinDistanceMetres = 40.0;
const _pickerZoom = 18.0;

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
  bool _confirming = false;

  // Locked when the screen opens — never updated again.
  LatLng? _gpsLatLng;
  double _pixelRadius = 67.0; // fallback before GPS is known

  // Only the ValueListenableBuilder for the pin icon rebuilds on drag.
  final _pinOffset = ValueNotifier<Offset>(Offset.zero);
  bool _pinInitialised = false;


  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_pinInitialised) return;
    _pinInitialised = true;

    final size = MediaQuery.of(context).size;
    _pinOffset.value = Offset(size.width / 2, size.height / 2);

    final gps = ref.read(locationProvider).value;
    if (gps != null) {
      _gpsLatLng = LatLng(gps.latitude, gps.longitude);
      _pixelRadius = geoPixelRadius(_maxPinDistanceMetres, _pickerZoom, gps.latitude);
    }
  }

  @override
  void dispose() {
    _pinOffset.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    final controller = _controller;
    if (controller == null || _confirming) return;
    setState(() => _confirming = true);
    final pos = _pinOffset.value;
    final latLng = await controller.toLatLng(Point(pos.dx, pos.dy));
    if (mounted) widget.onConfirm(latLng);
  }

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final styleUrl = 'https://api.maptiler.com/maps/streets-v2/style.json?key=$apiKey';

    final size = MediaQuery.of(context).size;
    final screenCenter = Offset(size.width / 2, size.height / 2);

    // TODO: replace with a loader — show map only once locationProvider has a first fix
    final initialTarget = _gpsLatLng ?? const LatLng(51.5074, -0.1278);

    return Scaffold(
      key: const Key('create-post-screen'),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (details) {
          final newPos = _pinOffset.value + details.delta;
          _pinOffset.value = clampToCircle(newPos, screenCenter, _pixelRadius);
        },
        child: Stack(
          children: [
            MapLibreMap(
              styleString: styleUrl,
              initialCameraPosition: CameraPosition(target: initialTarget, zoom: _pickerZoom),
              myLocationEnabled: true,
              myLocationTrackingMode: MyLocationTrackingMode.none,
              trackCameraPosition: false,
              scrollGesturesEnabled: false,
              zoomGesturesEnabled: false,
              rotateGesturesEnabled: false,
              tiltGesturesEnabled: false,
              doubleClickZoomEnabled: false,
              onMapCreated: (c) => _controller = c,
              onStyleLoadedCallback: () => setState(() => _styleLoaded = true),
            ),
            // 25 m boundary circle — static, never rebuilds.
            Center(
              child: SizedBox(
                width: _pixelRadius * 2,
                height: _pixelRadius * 2,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.black, width: 1.5),
                    color: Colors.black.withValues(alpha: 0.08),
                  ),
                ),
              ),
            ),
            // Only this widget rebuilds when the pin moves.
            ValueListenableBuilder<Offset>(
              valueListenable: _pinOffset,
              builder: (_, offset, _) => Positioned(
                left: offset.dx - 6,
                top: offset.dy - 6,
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.black,
                  ),
                ),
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
            Positioned(
              left: 16,
              right: 16,
              bottom: 24 + MediaQuery.of(context).padding.bottom,
              child: ElevatedButton(
                onPressed: _styleLoaded && !_confirming ? _confirm : null,
                child: const Text('Confirm location'),
              ),
            ),
          ],
        ),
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

  // Null while a submit is in flight — disables both action buttons.
  final Future<void> Function(
    String body,
    LatLng position,
    post_visibility.Visibility visibility,
    bool publish,
  )? onSubmit;

  @override
  State<PostFormStep> createState() => _PostFormStepState();
}

class _PostFormStepState extends State<PostFormStep> {
  final _bodyController = TextEditingController();
  post_visibility.Visibility _visibility = post_visibility.Visibility.public;
  bool _submitting = false;

  @override
  void dispose() {
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _handleSubmit({required bool publish}) async {
    final onSubmit = widget.onSubmit;
    if (onSubmit == null) return;
    setState(() => _submitting = true);
    await onSubmit(_bodyController.text.trim(), widget.position, _visibility, publish);
    if (mounted) setState(() => _submitting = false);
  }

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final styleUrl = 'https://api.maptiler.com/maps/streets-v2/style.json?key=$apiKey';

    final body = _bodyController.text;
    final remaining = _maxLength - body.length;
    final canDraft = !_submitting && widget.onSubmit != null;
    final canPublish = body.trim().isNotEmpty && canDraft;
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
                  onMapClick: (_, _) => widget.onBack(),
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
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: VisibilitySelector(
              value: _visibility,
              onChanged: (v) => setState(() => _visibility = v),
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
                  TextButton(
                    key: const Key('draft-button'),
                    onPressed: canDraft ? () => _handleSubmit(publish: false) : null,
                    child: const Text('Save as draft'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    key: const Key('post-button'),
                    onPressed: canPublish ? () => _handleSubmit(publish: true) : null,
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

  Future<void> _submit(
    String body,
    LatLng position,
    post_visibility.Visibility visibility,
    bool publish,
  ) async {
    setState(() => _submitting = true);
    try {
      final id = await createPost(
        body: body,
        lat: position.latitude,
        lng: position.longitude,
        visibility: visibility,
        publish: publish,
      );
      if (!publish) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Saved to drafts')),
          );
          context.pop();
        }
        return;
      }
      // Build the created post optimistically and hand it back to the map so it
      // can open straight onto it. username is a placeholder — the next feed
      // load replaces it with the server's value.
      final post = Post(
        id: id,
        userId: ref.read(authProvider)?.userId ?? '',
        username: 'me',
        body: body,
        lat: position.latitude,
        lng: position.longitude,
        postType: PostType.textOnly,
        visibility: visibility,
        pinnedAt: DateTime.now().toUtc(),
        isFriend: false,
      );
      if (mounted) context.pop(post);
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
