import 'package:flutter/material.dart';

import '../../api/posts_api.dart' as posts_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/visibility.dart' as post_visibility;
import 'visibility_selector.dart';

class EditPostSheet extends StatefulWidget {
  const EditPostSheet({
    super.key,
    required this.post,
    required this.onEdited,
    this.editPost,
  });

  final Post post;
  final void Function(Post updated) onEdited;

  // Nullable so production callers omit it (falls back to real API) and tests
  // inject a fake without needing a DI framework.
  final Future<void> Function(String id,
      {String? body, post_visibility.Visibility? visibility})? editPost;

  @override
  State<EditPostSheet> createState() => _EditPostSheetState();
}

class _EditPostSheetState extends State<EditPostSheet> {
  late final TextEditingController _bodyController;
  late post_visibility.Visibility _visibility;
  bool _saving = false;

  bool get _isDraft => widget.post.publishedAt == null;

  @override
  void initState() {
    super.initState();
    _bodyController = TextEditingController(text: widget.post.body);
    _visibility = widget.post.visibility;
  }

  @override
  void dispose() {
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final bodyChanged =
        _isDraft && _bodyController.text.trim() != widget.post.body;
    final visibilityChanged = _visibility != widget.post.visibility;

    if (!bodyChanged && !visibilityChanged) {
      Navigator.of(context).pop();
      return;
    }

    setState(() => _saving = true);
    try {
      final fn = widget.editPost ?? posts_api.editPost;
      await fn(
        widget.post.id,
        body: bodyChanged ? _bodyController.text.trim() : null,
        visibility: visibilityChanged ? _visibility : null,
      );

      final updated = Post(
        id: widget.post.id,
        userId: widget.post.userId,
        username: widget.post.username,
        body: bodyChanged ? _bodyController.text.trim() : widget.post.body,
        lat: widget.post.lat,
        lng: widget.post.lng,
        postType: widget.post.postType,
        visibility: _visibility,
        pinnedAt: widget.post.pinnedAt,
        isFriend: widget.post.isFriend,
        publishedAt: widget.post.publishedAt,
        imageUrl: widget.post.imageUrl,
        avatarUrl: widget.post.avatarUrl,
        displayName: widget.post.displayName,
      );

      widget.onEdited(updated);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to save')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_isDraft) ...[
            TextField(
              key: const Key('edit-body-field'),
              controller: _bodyController,
              maxLines: 4,
              decoration: const InputDecoration(
                hintText: 'Post body',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
          ],
          VisibilitySelector(
            value: _visibility,
            onChanged: (v) => setState(() => _visibility = v),
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            key: const Key('edit-save-button'),
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Save'),
          ),
        ],
      ),
    );
  }
}
