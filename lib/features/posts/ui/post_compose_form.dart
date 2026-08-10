import 'package:flutter/material.dart';

import 'package:geo_social/core/models/visibility.dart' as model;
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import './visibility_selector.dart';

const _maxBodyLength = 500;

/// Shared compose form used by both create-post and edit-draft flows.
///
/// The [media] slot renders the photo preview (local file or network image);
/// callers pass [SizedBox.shrink] when there is no photo.
///
/// Photo controls are driven by three props:
/// - [onCapturePhoto]: non-null on fresh compose; shows "Add photo" (no photo)
///   or "Retake" (photo present). Null on edit-draft, hiding capture controls.
/// - [hasPhoto]: whether a photo is currently attached (drives button labels
///   and the discard-changed guard).
/// - [onRemovePhoto]: non-null when a photo exists; shows "Remove photo".
///
/// [onDeactivate] is called with the current body/visibility whenever the form
/// deactivates (back-button pop) so callers can flush content to a provider
/// without watching every keystroke. The adjust-pin flow also calls it
/// explicitly before popping, making back-button deactivation a safe fallback.
///
/// [onAdjustPin] shows an "Adjust pin" button when non-null; callers pass null
/// to hide it (e.g. when editing an existing draft whose location is locked).
class PostComposeForm extends StatefulWidget {
  const PostComposeForm({
    super.key,
    required this.media,
    this.initialBody = '',
    this.initialVisibility = model.Visibility.public,
    this.initialHasPhoto = false,
    required this.onSaveDraft,
    required this.onPublish,
    required this.onDiscard,
    this.onAdjustPin,
    this.onDeactivate,
    this.isSubmitting = false,
    this.scrollController,
    this.onCapturePhoto,
    this.hasPhoto = false,
    this.onRemovePhoto,
  });

  final Widget media;
  final String initialBody;
  final model.Visibility initialVisibility;
  final bool initialHasPhoto;
  final void Function(String body, model.Visibility visibility) onSaveDraft;
  final void Function(String body, model.Visibility visibility) onPublish;
  final VoidCallback onDiscard;
  final VoidCallback? onAdjustPin;
  final void Function(String body, model.Visibility visibility)? onDeactivate;
  final bool isSubmitting;
  final ScrollController? scrollController;

  /// Triggers camera capture. Non-null on fresh compose; null on edit-draft.
  final Future<void> Function()? onCapturePhoto;

  /// Whether a photo is currently attached. Controls button labels and the
  /// discard-changed guard.
  final bool hasPhoto;

  /// Removes the current photo. Non-null only when a photo is present.
  final VoidCallback? onRemovePhoto;

  @override
  State<PostComposeForm> createState() => _PostComposeFormState();
}

class _PostComposeFormState extends State<PostComposeForm> {
  late final TextEditingController _bodyController;
  late final FocusNode _bodyFocus;
  final _bodyKey = GlobalKey();
  double _keyboardInset = 0;
  late model.Visibility _visibility;
  // Snapshot taken at mount — used by the discard guard to detect photo changes.
  late bool _initialHasPhoto;

  @override
  void initState() {
    super.initState();
    _bodyController = TextEditingController(text: widget.initialBody);
    _bodyFocus = FocusNode()..addListener(_onFocusChanged);
    _visibility = widget.initialVisibility;
    _initialHasPhoto = widget.initialHasPhoto;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    if (inset == _keyboardInset) return;
    // The keyboard arrives a frame or two after focus does, and it changes how
    // far the field has to travel — so re-run the lift when it lands.
    _keyboardInset = inset;
    if (_bodyFocus.hasFocus) _scrollBodyIntoView();
  }

  void _onFocusChanged() {
    if (_bodyFocus.hasFocus) _scrollBodyIntoView();
  }

  // Scrolls the photo off the top so the body field is the first thing under
  // the panel's chrome while typing.
  void _scrollBodyIntoView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = _bodyKey.currentContext;
      if (context == null || !mounted) return;
      Scrollable.ensureVisible(
        context,
        alignment: 0,
        // Explicit, not "only if off screen": the field can be in view and
        // still sit under the keyboard with the photo above it.
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void deactivate() {
    // deactivate() runs inside the build/teardown phase, where modifying a
    // provider is disallowed. Intentional exits (save / publish / adjust-pin)
    // already flush from their button handlers; this deferred call is the
    // safety net for involuntary removal (e.g. system back) and must run after
    // the frame so it doesn't mutate state mid-build.
    final flush = widget.onDeactivate;
    if (flush != null) {
      final body = _bodyController.text;
      final visibility = _visibility;
      Future(() => flush(body, visibility));
    }
    super.deactivate();
  }

  @override
  void dispose() {
    _bodyController.dispose();
    _bodyFocus
      ..removeListener(_onFocusChanged)
      ..dispose();
    super.dispose();
  }

  bool get _hasChanged =>
      _bodyController.text.trim() != widget.initialBody.trim() ||
      _visibility != widget.initialVisibility ||
      widget.hasPhoto != _initialHasPhoto;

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

  // Flush the typed content before stepping back to pin placement, so it's
  // restored when the compose form reopens. No-op while submitting.
  void _handleAdjustPin() {
    if (widget.isSubmitting) return;
    widget.onDeactivate?.call(_bodyController.text, _visibility);
    widget.onAdjustPin!();
  }

  @override
  Widget build(BuildContext context) {
    // Translucent so blank space still registers; the gesture arena gives
    // taps on real controls to those controls.
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _bodyFocus.unfocus,
      child: _buildPanel(context),
    );
  }

  Widget _buildPanel(BuildContext context) {
    return PanelScaffold(
      scrollController: widget.scrollController,
      // Discard has its own confirm-if-changed guard (below), so it overrides
      // the derived collapse-on-close — the final action still clears the
      // whole surface, same as every other panel's X.
      onClose: _confirmDiscard,
      // Adjust-pin returns to pin placement (create only); a draft's location
      // is locked, so it has no adjust action. PanelScaffold's back arrow is
      // reserved for stack navigation, so this rides in the trailing slot
      // until PanelHeader grows a leading slot of its own.
      trailing: widget.onAdjustPin == null
          ? null
          : IconButton(
              icon: const Icon(Icons.push_pin),
              tooltip: 'Adjust pin',
              onPressed: _handleAdjustPin,
            ),
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              widget.media,
              if (widget.onCapturePhoto != null || widget.onRemovePhoto != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Row(
                    children: [
                      if (widget.onCapturePhoto != null)
                        TextButton.icon(
                          onPressed: widget.isSubmitting
                              ? null
                              : widget.onCapturePhoto,
                          icon: const Icon(Icons.camera_alt_outlined, size: 18),
                          label: Text(widget.hasPhoto ? 'Retake' : 'Add photo'),
                        ),
                      if (widget.onRemovePhoto != null)
                        TextButton.icon(
                          onPressed: widget.isSubmitting
                              ? null
                              : widget.onRemovePhoto,
                          icon: const Icon(Icons.delete_outline, size: 18),
                          label: const Text('Remove photo'),
                        ),
                    ],
                  ),
                ),
              Padding(
                key: _bodyKey,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: TextField(
                  controller: _bodyController,
                  focusNode: _bodyFocus,
                  maxLength: _maxBodyLength,
                  maxLines: 5,
                  minLines: 3,
                  decoration: const InputDecoration(
                    hintText: "What's happening here?",
                  ),
                ),
              ),
              // The body is multi-line, so the return key stays a newline and
              // dismissal needs a control of its own.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: _bodyFocus.unfocus,
                    child: const Text('Done'),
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
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: widget.isSubmitting
                          ? null
                          : () => widget.onSaveDraft(
                              _bodyController.text,
                              _visibility,
                            ),
                      child: const Text('Save draft'),
                    ),
                    const SizedBox(width: 8),
                    // The only thing here that tracks each keystroke — so
                    // typing doesn't rebuild the form and its photo.
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _bodyController,
                      builder: (context, value, _) {
                        final canPublish =
                            value.text.trim().isNotEmpty &&
                            !widget.isSubmitting;
                        return ElevatedButton(
                          onPressed: canPublish
                              ? () => widget.onPublish(
                                  _bodyController.text,
                                  _visibility,
                                )
                              : null,
                          child: widget.isSubmitting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Publish'),
                        );
                      },
                    ),
                  ],
                ),
              ),
              // Keyboard-height tail: without extent past the content there is
              // nothing to scroll, and the field can't clear the keyboard.
              SizedBox(height: 16 + _keyboardInset),
            ],
          ),
        ),
      ],
    );
  }
}
