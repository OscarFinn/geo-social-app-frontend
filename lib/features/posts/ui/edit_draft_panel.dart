import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/visibility.dart' as model;
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/profile/drafts_provider.dart';
import '../posts_api.dart' as posts_api;
import './post_compose_form.dart';

/// Compose panel for editing an existing draft. Thin wrapper around
/// [PostComposeForm] that supplies the draft's fixed coordinates as a
/// read-only header. API calls and provider mutations happen here;
/// future media (photo thumbnail) goes in [_FixedLocationHeader] only.
class EditDraftPanel extends ConsumerStatefulWidget {
  const EditDraftPanel({
    super.key,
    required this.draft,
    this.scrollController,
    // Nullable so tests inject fakes; production callers omit them.
    this.editPost,
    this.publishPost,
  });

  final Post draft;
  final ScrollController? scrollController;
  final Future<void> Function(String id,
      {String? body, model.Visibility? visibility})? editPost;
  final Future<String> Function(String id)? publishPost;

  @override
  ConsumerState<EditDraftPanel> createState() => _EditDraftPanelState();
}

class _EditDraftPanelState extends ConsumerState<EditDraftPanel> {
  bool _saving = false;

  Future<void> _handleSave(String body, model.Visibility vis) async {
    final bodyChanged = body.trim() != widget.draft.body.trim();
    final visChanged = vis != widget.draft.visibility;

    if (bodyChanged || visChanged) {
      setState(() => _saving = true);
      try {
        final fn = widget.editPost ?? posts_api.editPost;
        await fn(
          widget.draft.id,
          body: bodyChanged ? body.trim() : null,
          visibility: visChanged ? vis : null,
        );
        final updated = Post(
          id: widget.draft.id,
          userId: widget.draft.userId,
          username: widget.draft.username,
          body: bodyChanged ? body.trim() : widget.draft.body,
          lat: widget.draft.lat,
          lng: widget.draft.lng,
          postType: widget.draft.postType,
          visibility: visChanged ? vis : widget.draft.visibility,
          pinnedAt: widget.draft.pinnedAt,
          isFriend: widget.draft.isFriend,
          publishedAt: widget.draft.publishedAt,
          imageUrl: widget.draft.imageUrl,
          avatarUrl: widget.draft.avatarUrl,
          displayName: widget.draft.displayName,
        );
        ref.read(draftsProvider.notifier).updateDraft(updated);
        if (mounted) setState(() => _saving = false);
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Failed to save')),
          );
          setState(() => _saving = false);
        }
        return;
      }
    }

    if (mounted) ref.read(panelStackProvider.notifier).pop();
  }

  Future<void> _handlePublish(String body, model.Visibility vis) async {
    setState(() => _saving = true);
    try {
      final bodyChanged = body.trim() != widget.draft.body.trim();
      final visChanged = vis != widget.draft.visibility;

      if (bodyChanged || visChanged) {
        final editFn = widget.editPost ?? posts_api.editPost;
        await editFn(
          widget.draft.id,
          body: bodyChanged ? body.trim() : null,
          visibility: visChanged ? vis : null,
        );
      }

      final pubFn = widget.publishPost ?? posts_api.publishPost;
      await pubFn(widget.draft.id);
      ref.read(draftsProvider.notifier).removeDraft(widget.draft.id);
      if (mounted) setState(() => _saving = false);
      if (mounted) ref.read(panelStackProvider.notifier).pop();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to publish')),
        );
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PostComposeForm(
      media: _FixedLocationHeader(lat: widget.draft.lat, lng: widget.draft.lng),
      initialBody: widget.draft.body,
      initialVisibility: widget.draft.visibility,
      onSaveDraft: _handleSave,
      onPublish: _handlePublish,
      onDiscard: () => ref.read(panelStackProvider.notifier).pop(),
      isSubmitting: _saving,
      scrollController: widget.scrollController,
    );
  }
}

class _FixedLocationHeader extends StatelessWidget {
  const _FixedLocationHeader({required this.lat, required this.lng});

  final double lat;
  final double lng;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 80,
      color: Colors.grey[200],
      alignment: Alignment.center,
      child: Text(
        '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}
