import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/visibility.dart' as model;
import '../../providers/sources/pin_capture_provider.dart';
import '../posts/visibility_selector.dart';
import 'package:geo_social/core/navigation/panel_header.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';

const _maxBodyLength = 500;

/// Compose form for creating a post. Body and visibility live here as local
/// state; only the pin position comes from [pinCaptureProvider].
/// Callbacks carry (body, visibility) so the call site owns the API call.
class CreatePostPanel extends ConsumerStatefulWidget {
  const CreatePostPanel({
    super.key,
    required this.onSaveDraft,
    required this.onPublish,
    required this.onDiscard,
    this.isSubmitting = false,
    this.scrollController,
  });

  final void Function(String body, model.Visibility visibility) onSaveDraft;
  final void Function(String body, model.Visibility visibility) onPublish;
  final VoidCallback onDiscard;
  final bool isSubmitting;
  final ScrollController? scrollController;

  @override
  ConsumerState<CreatePostPanel> createState() => _CreatePostPanelState();
}

class _CreatePostPanelState extends ConsumerState<CreatePostPanel> {
  final _bodyController = TextEditingController();
  model.Visibility _visibility = model.Visibility.public;

  @override
  void dispose() {
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _confirmDiscard() async {
    if (_bodyController.text.trim().isEmpty) {
      widget.onDiscard();
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: const Text('Discard this post?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (confirmed == true) widget.onDiscard();
  }

  @override
  Widget build(BuildContext context) {
    final capture = ref.watch(pinCaptureProvider);
    final body = _bodyController.text;
    final canPublish = body.trim().isNotEmpty;

    return PanelScaffold(
      scrollController: widget.scrollController,
      header: PanelHeader(onClose: _confirmDiscard),
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _LocationHeader(lat: capture.lat, lng: capture.lng),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: TextField(
                  controller: _bodyController,
                  maxLength: _maxBodyLength,
                  maxLines: 5,
                  minLines: 3,
                  decoration: const InputDecoration(hintText: "What's happening here?"),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: VisibilitySelector(
                  value: _visibility,
                  onChanged: (v) => setState(() => _visibility = v),
                ),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: widget.isSubmitting
                          ? null
                          : () => widget.onSaveDraft(body, _visibility),
                      child: const Text('Save draft'),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: (canPublish && !widget.isSubmitting)
                          ? () => widget.onPublish(body, _visibility)
                          : null,
                      child: widget.isSubmitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Publish'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ],
    );
  }
}

class _LocationHeader extends StatelessWidget {
  const _LocationHeader({required this.lat, required this.lng});

  final double? lat;
  final double? lng;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 80,
      color: Colors.grey[200],
      alignment: Alignment.center,
      child: lat != null && lng != null
          ? Text(
              '${lat!.toStringAsFixed(5)}, ${lng!.toStringAsFixed(5)}',
              style: Theme.of(context).textTheme.bodySmall,
            )
          : const Text('No location'),
    );
  }
}
