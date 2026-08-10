import 'package:flutter/material.dart';

/// Photo preview for the compose panel's media slot.
///
/// Frames at 4:3 in the photo's own orientation (3:4 for a portrait shot). The
/// frame is fixed because the panel is a sliver list: an unbounded photo pushes
/// the body field and actions off the bottom.
class ComposeMediaPreview extends StatefulWidget {
  const ComposeMediaPreview({super.key, required this.image});

  final ImageProvider image;

  @override
  State<ComposeMediaPreview> createState() => _ComposeMediaPreviewState();
}

class _ComposeMediaPreviewState extends State<ComposeMediaPreview> {
  static const double _landscape = 4 / 3;
  static const double _portrait = 3 / 4;

  ImageStream? _stream;
  ImageStreamListener? _listener;

  /// Holds at landscape until the photo resolves and its orientation is known.
  double _aspectRatio = _landscape;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(ComposeMediaPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.image != oldWidget.image) _resolve();
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  void _resolve() {
    final stream = widget.image.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _detach();
    _listener = ImageStreamListener(_onImage);
    _stream = stream..addListener(_listener!);
  }

  void _detach() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  void _onImage(ImageInfo info, bool synchronousCall) {
    final ratio = info.image.width >= info.image.height
        ? _landscape
        : _portrait;
    // This listener owns the handle it was handed; Image holds its own.
    info.dispose();
    if (!mounted || ratio == _aspectRatio) return;
    if (synchronousCall) {
      // A cached photo resolves inside build, where setState is illegal.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _aspectRatio = ratio);
      });
    } else {
      setState(() => _aspectRatio = ratio);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: _aspectRatio,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Image(
            // Decode to display size: a camera frame is far wider than the
            // slot ever draws, and the full raster would sit in the cache.
            image: ResizeImage(
              widget.image,
              width:
                  (constraints.maxWidth *
                          MediaQuery.devicePixelRatioOf(context))
                      .round(),
              policy: ResizeImagePolicy.fit,
            ),
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) => ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: Center(
                child: Icon(
                  Icons.broken_image_outlined,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
