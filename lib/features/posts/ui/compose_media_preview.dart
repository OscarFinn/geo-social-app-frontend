import 'package:flutter/material.dart';

/// Photo preview for the compose panel's media slot.
///
/// Fits the whole photo inside whatever bounded box its parent gives it, so
/// a portrait keeps its edges instead of being cropped to fill.
class ComposeMediaPreview extends StatelessWidget {
  const ComposeMediaPreview({super.key, required this.image});

  final ImageProvider image;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return Image(
          // Decode to display size: a camera frame is far wider than the
          // slot ever draws, and the full raster would sit in the cache.
          image: ResizeImage(
            image,
            width:
                (constraints.maxWidth * MediaQuery.devicePixelRatioOf(context))
                    .round(),
            policy: ResizeImagePolicy.fit,
          ),
          fit: BoxFit.contain,
          width: double.infinity,
          height: double.infinity,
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
    );
  }
}
