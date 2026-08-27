/// The create-post surface's two rendered halves that read compose state
/// directly: the form the panel sheet mounts for a `CreatePostEntry`, and the
/// marker preview standing in for the pin on the map behind it. The actions
/// either one fires belong to [PinPlacementSurface], reached through its
/// controller.
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart' hide Visibility;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import '../../../camera/photo_capture.dart';
import '../../../posts/create_post_provider.dart';
import '../../../posts/ui/compose_media_preview.dart';
import '../../../posts/ui/post_compose_form.dart';
import './compose_marker_preview.dart';
import './pin_placement_surface.dart';

/// The compose form as the panel sheet mounts it, for a fresh create or an
/// edit-draft alike.
class ComposeFormPanel extends ConsumerWidget {
  const ComposeFormPanel({
    super.key,
    required this.draft,
    required this.scrollController,
    required this.placement,
  });

  /// The draft being edited; null for a fresh create.
  final Post? draft;
  final ScrollController? scrollController;
  final PinPlacementController placement;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cp = ref.read(composeProvider);
    // Capture the notifier at build time so the deactivate callback holds a
    // direct reference. Calling notifier methods doesn't traverse the Flutter
    // ancestor chain, which would fail if the callback fires during tree teardown.
    final notifier = ref.read(composeProvider.notifier);

    // Watch only the photo slice so the form rebuilds when the camera returns
    // or the user removes a photo, without triggering on unrelated state changes.
    final (photo: photo, photoCleared: photoCleared) = ref.watch(
      composeProvider.select(
        (s) => (photo: s.photo, photoCleared: s.photoCleared),
      ),
    );
    final existingImage = draft?.image;
    final hasPhoto = photo != null || (!photoCleared && existingImage != null);

    Widget media = const SizedBox.shrink();
    if (photo != null) {
      media = ComposeMediaPreview(image: FileImage(File(photo.path)));
    } else if (!photoCleared && existingImage != null) {
      media = ComposeMediaPreview(
        image: ref.watch(postImageResolverProvider)(
          existingImage,
          MediaVariant.postFull,
        ),
      );
    }

    Future<void> capturePhoto() async {
      final capture = ref.read(capturePhotoProvider);
      final file = await capture(context);
      if (file != null) notifier.setPhoto(file);
    }

    return PostComposeForm(
      media: media,
      initialBody: cp.body,
      initialVisibility: cp.visibility,
      // Baseline: had a photo at the moment the surface opened.
      initialHasPhoto: existingImage != null,
      onSaveDraft: placement.saveDraftFromCompose,
      onPublish: placement.publishFromCompose,
      onDiscard: placement.cancelCreate,
      onDeactivate: (body, vis) {
        notifier.setBody(body);
        notifier.setVisibility(vis);
      },
      onBodyChanged: (body) => placement.composeBody.value = body,
      // Adjust-pin only for fresh creates; drafts have a locked location.
      onAdjustPin: draft == null ? placement.adjustPin : null,
      isSubmitting: ref.watch(composeProvider.select((s) => s.submitting)),
      // Camera controls: capture only available on fresh compose, not edit-draft.
      onCapturePhoto: draft == null ? capturePhoto : null,
      hasPhoto: hasPhoto,
      onRemovePhoto: hasPhoto ? notifier.clearPhoto : null,
      scrollController: scrollController,
    );
  }
}

/// Derives [ComposeMarkerPreview]'s inputs from compose state and mounts it
/// while a `CreatePostEntry` is on top. The hasPhoto switch mirrors
/// [ComposeFormPanel]'s exactly, so the panel and the preview never disagree
/// about which form is showing.
class ComposeMarkerPreviewHost extends ConsumerWidget {
  const ComposeMarkerPreviewHost({
    super.key,
    required this.insets,
    required this.settled,
    required this.body,
  });

  final EdgeInsets insets;
  final bool settled;
  final ValueListenable<String> body;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final top = ref.watch(
      panelStackProvider.select((s) => s.isEmpty ? null : s.last),
    );
    if (top is! CreatePostEntry) return const SizedBox.shrink();

    final createPost = ref.watch(composeProvider);
    final existingImage = top.draft?.image;
    final hasPhoto =
        createPost.photo != null ||
        (!createPost.photoCleared && existingImage != null);
    final photoProvider =
        (createPost.photo == null &&
            !createPost.photoCleared &&
            existingImage != null)
        ? ref.watch(postImageResolverProvider)(
            existingImage,
            MediaVariant.postFull,
          )
        : null;

    return ComposeMarkerPreview(
      insets: insets,
      settled: settled,
      body: body,
      hasPhoto: hasPhoto,
      photoFile: createPost.photo,
      photoProvider: photoProvider,
    );
  }
}
