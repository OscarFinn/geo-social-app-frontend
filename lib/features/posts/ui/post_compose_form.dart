import 'dart:math' show max;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'package:geo_social/core/models/visibility.dart' as model;
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import './compose_visibility_control.dart';

/// Longest body the server accepts, counted as [bodyLength] counts.
const int kComposeMaxBodyLength = 1000;

/// [body]'s length as the server measures it: Unicode scalar values, so an
/// emoji is one. `String.length` counts it twice.
int bodyLength(String body) => body.runes.length;

/// Clear space above a text-only caption, below the panel's close chrome.
/// Tunable.
const double kComposeCaptionTopGap = 44;

/// Corner radius shared by the caption's idle and editing boxes. Tunable.
const double kComposeCaptionRadius = 12;

/// Padding inside the caption's box, shared by both states.
const EdgeInsets kComposeCaptionPadding = EdgeInsets.fromLTRB(12, 10, 12, 10);

/// The photo's share of the space the two button rows leave. Tunable.
const double kComposePhotoShare = 5 / 8;

/// Fixed, not intrinsic, so the photo/caption split reserves exactly what
/// these rows render — the same reason post_card.dart pins its own.
const double kComposeControlsRowHeight = 56;
const double kComposeActionsRowHeight = 64;

/// Blur applied to the form behind the editing caption. Tunable.
const double kComposeEditingBlur = 6;

/// Clearance the editing caption leaves below the panel's top edge. Tunable.
const double kComposeEditingTopClearance = 56;

/// Shared compose form used by both create-post and edit-draft flows.
///
/// Each optional callback doubles as the switch for the control that fires
/// it: null [onCapturePhoto] hides the camera, null [onAdjustPin] hides the
/// pin, null [onRemovePhoto] hides remove.
///
/// [onDeactivate] is called with the current body/visibility on deactivation
/// so callers can flush content to a provider without watching every
/// keystroke.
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
    this.onBodyChanged,
    this.isSubmitting = false,
    this.onCapturePhoto,
    this.hasPhoto = false,
    this.onRemovePhoto,
    this.scrollController,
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

  /// Fired on every keystroke in the caption field -- a live feed for a
  /// caller that wants each change as it's typed, distinct from
  /// [onDeactivate]'s one-shot flush on exit.
  final void Function(String body)? onBodyChanged;

  final bool isSubmitting;

  /// Triggers camera capture. Non-null on fresh compose; null on edit-draft.
  final Future<void> Function()? onCapturePhoto;

  /// Whether a photo is currently attached. Controls the camera tooltip and
  /// the discard-changed guard.
  final bool hasPhoto;

  /// Removes the current photo. Non-null only when a photo is present.
  final VoidCallback? onRemovePhoto;

  /// The sheet's own controller, handed straight to the scaffold's scroll
  /// view so dragging the content moves the sheet.
  final ScrollController? scrollController;

  @override
  State<PostComposeForm> createState() => _PostComposeFormState();
}

class _PostComposeFormState extends State<PostComposeForm> {
  late final TextEditingController _bodyController;
  late final FocusNode _bodyFocus;
  late model.Visibility _visibility;
  bool _captionExpanded = false;
  /// Drives the view swap. Not derived from the focus node: idle renders no
  /// TextField, so there is nothing for it to attach to until this flips.
  bool _editing = false;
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

  // Only losing focus is driven from here; _enterEditing drives gaining it.
  void _onFocusChanged() {
    if (!_bodyFocus.hasFocus && _editing) setState(() => _editing = false);
  }

  void _enterEditing() => setState(() => _editing = true);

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

  void _toggleCaptionExpanded() {
    setState(() => _captionExpanded = !_captionExpanded);
  }

  /// Publishes, or says why it can't. The server refuses a body over
  /// [kComposeMaxBodyLength], so the refusal happens here rather than as a
  /// failed request the user has to interpret.
  void _handlePublish() {
    final over = bodyLength(_bodyController.text) - kComposeMaxBodyLength;
    if (over > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Your post is $over character${over == 1 ? '' : 's'} too long',
          ),
        ),
      );
      return;
    }
    widget.onPublish(_bodyController.text, _visibility);
  }

  @override
  Widget build(BuildContext context) {
    // Photo and caption take measured shares of the panel rather than flex,
    // which is what lets the form live inside a scroll view: flex needs a
    // bounded height and a scroll view gives its children none.
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        children: [
          Positioned.fill(child: _buildForm(context, constraints.maxHeight)),
          // Floats over the form rather than replacing it, so the post you
          // are writing into stays visible behind the blur.
          if (_editing) ...[
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: kComposeEditingBlur,
                  sigmaY: kComposeEditingBlur,
                ),
                child: ColoredBox(
                  color: Theme.of(
                    context,
                  ).colorScheme.surface.withValues(alpha: 0.4),
                ),
              ),
            ),
            Positioned.fill(
              child: _buildEditing(context, constraints.maxHeight),
            ),
          ],
        ],
      ),
    );
  }

  /// The form itself, in the shared panel scaffold — which owns the close and
  /// back chrome, so this never draws its own.
  Widget _buildForm(BuildContext context, double panelHeight) {
    return PanelScaffold(
      scrollController: widget.scrollController,
      onClose: _confirmDiscard,
      slivers: [
        SliverToBoxAdapter(child: _buildContent(context, panelHeight)),
      ],
    );
  }

  /// Photo and caption share whatever the two fixed-height rows leave. An
  /// expanded caption takes its text's full height instead of its share,
  /// pushing the content past the panel for the scroll view to reach.
  Widget _buildContent(BuildContext context, double panelHeight) {
    final hasPhoto = widget.hasPhoto;
    final rows = kComposeControlsRowHeight + kComposeActionsRowHeight;
    final free = max(0.0, panelHeight - rows);
    final photoHeight = hasPhoto ? free * kComposePhotoShare : 0.0;
    final captionShare = hasPhoto
        ? free - photoHeight
        : free - kComposeCaptionTopGap;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // A photo can run flush to the panel's top edge; text cannot — it
        // would sit under the close chrome and hard against the rounded
        // corner.
        if (hasPhoto)
          SizedBox(height: photoHeight, child: _buildPhoto(context))
        else
          const SizedBox(height: kComposeCaptionTopGap),
        // Empty while editing: the overlay above is showing this same text.
        if (!_editing) _buildCaptionSection(context, captionShare),
        if (_editing) SizedBox(height: captionShare),
        _buildControlsRow(context),
        _buildActionsRow(context),
      ],
    );
  }

  Widget _buildPhoto(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(child: widget.media),
        if (widget.onRemovePhoto != null)
          Positioned(
            // Bottom, not top: the panel's own close chrome already owns the
            // top-right corner and would otherwise sit on top of this.
            bottom: 4,
            right: 4,
            child: IconButton(
              key: const Key('compose-remove-photo-button'),
              icon: const Icon(Icons.close),
              tooltip: 'Remove photo',
              onPressed: widget.isSubmitting ? null : widget.onRemovePhoto,
            ),
          ),
      ],
    );
  }

  /// The idle caption's box and the expand control beneath it.
  ///
  /// Collapsed the box fills [share], snapped down to whole lines so the gap
  /// under the text matches the gap above. Expanded it takes the text's full
  /// height and the panel scrolls to reach it.
  Widget _buildCaptionSection(BuildContext context, double share) {
    final body = _bodyController.text;
    final style =
        Theme.of(context).textTheme.bodyLarge ?? const TextStyle(fontSize: 16);
    final lineHeight = (style.fontSize ?? 16) * (style.height ?? 1.2);
    final textHeight = body.isEmpty
        ? lineHeight
        : _textHeight(context, body, style);

    final padding = kComposeCaptionPadding.vertical;
    // Whole lines only. Filling the space exactly would leave a part-line at
    // the bottom, which reads as a bigger gap under the text than above it.
    final fitLines = max(1, ((share - padding) / lineHeight).floor());
    final collapsedInner = fitLines * lineHeight;
    // Only worth offering when the text genuinely needs more room than the
    // collapsed box gives it.
    final overflows = body.isNotEmpty && textHeight > collapsedInner + 1;

    // Expanded takes the text's full height, uncapped — capping it at [share]
    // would leave it the size it already was, since collapsed fills [share]
    // bar the part-line. Growing past the panel is the point: the scroll view
    // reaches the rest.
    final inner = _captionExpanded ? textHeight : collapsedInner;
    final boxHeight = inner + padding;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Tap-to-enter only. Dismissal belongs to the editing overlay, whose
        // own region knows to exempt the text selection toolbar.
        GestureDetector(
          key: const Key('compose-caption-box'),
          behavior: HitTestBehavior.opaque,
          onTap: _enterEditing,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SizedBox(
              height: boxHeight,
              child: _captionFrame(
                context,
                child: _buildCaptionText(context, body, style, inner),
              ),
            ),
          ),
        ),
        if (overflows || _captionExpanded)
          // Under the box's bottom-right corner, its right edge flush with
          // the box's — hence the same horizontal inset the box itself uses.
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const Key('compose-caption-expand'),
                onPressed: _toggleCaptionExpanded,
                style: _compactButtonStyle,
                child: Text(_captionExpanded ? 'Collapse' : 'Expand'),
              ),
            ),
          ),
      ],
    );
  }

  /// [body]'s natural height at [style], wrapped to the caption box's width.
  double _textHeight(BuildContext context, String body, TextStyle style) {
    final width =
        MediaQuery.of(context).size.width -
        32 -
        kComposeCaptionPadding.horizontal;
    final painter = TextPainter(
      text: TextSpan(text: body, style: style),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: max(0, width));
    return painter.height;
  }

  /// Drops the 48px minimum tap target and default padding. Sets nothing
  /// else, so a filled button stays filled.
  static final ButtonStyle _compactButtonStyle = ButtonStyle(
    minimumSize: WidgetStateProperty.all(Size.zero),
    padding: WidgetStateProperty.all(
      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    ),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.compact,
  );

  /// [_compactButtonStyle] with enough vertical padding to read as a button
  /// rather than a label — Done is the caption's only real action.
  static final ButtonStyle _doneButtonStyle = _compactButtonStyle.copyWith(
    padding: WidgetStateProperty.all(
      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
    ),
  );

  /// Characters left, going red once the body is longer than the server takes.
  Widget _buildRemainingCount(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _bodyController,
      builder: (context, value, _) {
        final remaining = kComposeMaxBodyLength - bodyLength(value.text);
        final over = remaining < 0;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '$remaining',
            key: const Key('compose-caption-remaining'),
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: over ? scheme.error : scheme.onSurfaceVariant,
              fontWeight: over ? FontWeight.w600 : null,
            ),
          ),
        );
      },
    );
  }

  /// The caption's box, shared by the idle and editing states so the two
  /// read as the same control in two positions rather than two controls.
  Widget _captionFrame(BuildContext context, {required Widget child}) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(kComposeCaptionRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: child,
      ),
    );
  }

  /// The caption's text, capped to the lines that fit [innerHeight] so it
  /// fills its box and ellipses at the bottom. Without a cap a `Text` with
  /// ellipsis renders a single line, however tall its box is.
  Widget _buildCaptionText(
    BuildContext context,
    String body,
    TextStyle style,
    double innerHeight,
  ) {
    if (body.isEmpty) {
      return Align(
        alignment: Alignment.topLeft,
        child: Text(
          "What's happening here?",
          style: style.copyWith(color: Theme.of(context).hintColor),
        ),
      );
    }
    final lineHeight = (style.fontSize ?? 16) * (style.height ?? 1.2);
    final lines = max(1, (innerHeight / lineHeight).floor());
    return Text(
      body,
      key: const Key('compose-caption-text'),
      style: style,
      maxLines: _captionExpanded ? null : lines,
      overflow: _captionExpanded
          ? TextOverflow.clip
          : TextOverflow.ellipsis,
    );
  }

  // Camera, visibility, adjust pin — spaced evenly across the full width.
  // Camera/adjust-pin come and go with their callbacks; visibility is always
  // available.
  Widget _buildControlsRow(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          if (widget.onCapturePhoto != null)
            IconButton(
              key: const Key('compose-camera-button'),
              icon: const Icon(Icons.camera_alt_outlined),
              tooltip: widget.hasPhoto ? 'Retake' : 'Add photo',
              onPressed: widget.isSubmitting ? null : widget.onCapturePhoto,
            ),
          ComposeVisibilityControl(
            value: _visibility,
            onChanged: (v) => setState(() => _visibility = v),
          ),
          if (widget.onAdjustPin != null)
            IconButton(
              key: const Key('compose-adjust-pin-button'),
              icon: const Icon(Icons.push_pin),
              tooltip: 'Adjust pin',
              onPressed: widget.isSubmitting ? null : _handleAdjustPin,
            ),
        ],
      ),
    );
  }

  Widget _buildActionsRow(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            onPressed: widget.isSubmitting
                ? null
                : () =>
                      widget.onSaveDraft(_bodyController.text, _visibility),
            child: const Text('Save draft'),
          ),
          const SizedBox(width: 8),
          // The only thing here that tracks each keystroke — so typing
          // doesn't rebuild the form and its photo.
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _bodyController,
            builder: (context, value, _) {
              // Left enabled when the body is too long, so the tap has
              // somewhere to say why. A dead button explains nothing.
              final canPublish =
                  value.text.trim().isNotEmpty && !widget.isSubmitting;
              return ElevatedButton(
                onPressed: canPublish ? _handlePublish : null,
                child: widget.isSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Publish'),
              );
            },
          ),
        ],
      ),
    );
  }

  // Editing: sits on the keyboard, growing upward from it and capped short of
  // the panel's top; past that the field scrolls inside its own box.
  Widget _buildEditing(BuildContext context, double panelHeight) {
    // The panel underneath keeps its height through the keyboard's arrival,
    // so clearing the keyboard is this overlay's own job. Read from the view,
    // not MediaQuery: the map screen's Scaffold no longer resizes, and its
    // insets are physical px, hence the ratio.
    final view = View.of(context);
    final keyboard = view.viewInsets.bottom / view.devicePixelRatio;
    // Grows until it reaches the panel's top, less the clearance the close
    // chrome needs; past that the field scrolls inside its own box.
    final maxHeight = max(
      0.0,
      panelHeight - keyboard - kComposeEditingTopClearance,
    );
    return Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              // Anything outside this box is a Done. The group id exempts
              // the selection toolbar, which renders in the root overlay
              // well outside these bounds.
              child: TapRegion(
                groupId: EditableText,
                onTapOutside: (_) => _bodyFocus.unfocus(),
                child: _captionFrame(
                  context,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(
                        child: TextField(
                          controller: _bodyController,
                          focusNode: _bodyFocus,
                          autofocus: true,
                          onChanged: widget.onBodyChanged,
                          // Deliberately unenforced: the field lets you type
                          // past the limit so the overflow is visible and
                          // editable, rather than swallowing keystrokes with
                          // no explanation. Publish is what refuses.
                          maxLines: null,
                          minLines: 1,
                          decoration: const InputDecoration(
                            hintText: "What's happening here?",
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          _buildRemainingCount(context),
                          const Spacer(),
                          // The done signal — dismisses the keyboard, never
                          // publishes.
                          FilledButton(
                            key: const Key('compose-caption-done'),
                            onPressed: _bodyFocus.unfocus,
                            style: _doneButtonStyle,
                            child: const Text('Done'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
  }
}
