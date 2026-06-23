import 'package:flutter/material.dart';

import 'package:geo_social/core/models/visibility.dart' as model;
import 'package:geo_social/core/navigation/panel_header.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import './visibility_selector.dart';

const _maxBodyLength = 500;

/// Shared compose form used by both create-post and edit-draft flows.
///
/// The [media] slot is the only part that differs between the two: create
/// supplies a live-capture header; edit-draft supplies a read-only location
/// header. Everything else — body field, visibility selector, button row, and
/// the discard-confirm guard — lives here.
///
/// The discard guard fires when body or visibility has changed from the
/// [initialBody]/[initialVisibility] seeds, so it works correctly for both
/// a fresh compose (initial = empty) and an edit (initial = saved draft values).
class PostComposeForm extends StatefulWidget {
  const PostComposeForm({
    super.key,
    required this.media,
    this.initialBody = '',
    this.initialVisibility = model.Visibility.public,
    required this.onSaveDraft,
    required this.onPublish,
    required this.onDiscard,
    this.isSubmitting = false,
    this.scrollController,
  });

  final Widget media;
  final String initialBody;
  final model.Visibility initialVisibility;
  final void Function(String body, model.Visibility visibility) onSaveDraft;
  final void Function(String body, model.Visibility visibility) onPublish;
  final VoidCallback onDiscard;
  final bool isSubmitting;
  final ScrollController? scrollController;

  @override
  State<PostComposeForm> createState() => _PostComposeFormState();
}

class _PostComposeFormState extends State<PostComposeForm> {
  late final TextEditingController _bodyController;
  late model.Visibility _visibility;

  @override
  void initState() {
    super.initState();
    _bodyController = TextEditingController(text: widget.initialBody);
    _visibility = widget.initialVisibility;
  }

  @override
  void dispose() {
    _bodyController.dispose();
    super.dispose();
  }

  bool get _hasChanged =>
      _bodyController.text.trim() != widget.initialBody.trim() ||
      _visibility != widget.initialVisibility;

  Future<void> _confirmDiscard() async {
    if (!_hasChanged) {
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
              widget.media,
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
