import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/visibility.dart' as model;
import '../pin_capture_provider.dart';
import './post_compose_form.dart';

/// Compose panel for creating a new post. Thin wrapper around [PostComposeForm]
/// that supplies the live-capture location header from [pinCaptureProvider].
/// Future camera capture affordances go in [_LiveLocationHeader] only.
class CreatePostPanel extends ConsumerWidget {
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
  Widget build(BuildContext context, WidgetRef ref) {
    final capture = ref.watch(pinCaptureProvider);
    return PostComposeForm(
      media: _LiveLocationHeader(lat: capture.lat, lng: capture.lng),
      onSaveDraft: onSaveDraft,
      onPublish: onPublish,
      onDiscard: onDiscard,
      isSubmitting: isSubmitting,
      scrollController: scrollController,
    );
  }
}

class _LiveLocationHeader extends StatelessWidget {
  const _LiveLocationHeader({required this.lat, required this.lng});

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
