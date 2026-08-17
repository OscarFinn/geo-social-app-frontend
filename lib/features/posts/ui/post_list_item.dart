import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/utils/time_utils.dart';
import '../focal_post_provider.dart';
import 'post_action_bar.dart';

/// Fraction of the middle-detent list viewport height a photo post's inline
/// image occupies — sized to fill most of the band with the next card
/// peeking in below it (the "1.x posts visible" list feel), never a fixed
/// pixel height. Applied to `screenHeight * PanelUxPolicy.mediumFraction`.
const kListPhotoViewportFraction = 2 / 3;

/// Base tint colour for the focal list item's background highlight, applied
/// at [kFocalHighlightOpacity] — not baked into the colour's own alpha, so
/// either can be retuned independently.
const kFocalHighlightColor = Colors.blue;

/// Opacity [kFocalHighlightColor] renders at behind the focal item. Kept
/// subtle by design; the marker pass layers richer feedback (camera
/// centring, sticky leaders) onto the same [focalPostProvider] signal.
const kFocalHighlightOpacity = 0.06;

class PostListItem extends ConsumerWidget {
  const PostListItem({
    super.key,
    required this.post,
    required this.onTap,
    this.onDeleted,
    this.onEdited,
    this.onAuthorTap,
  });

  final Post post;
  final VoidCallback onTap;
  final void Function(String postId)? onDeleted;
  final void Function(Post post)? onEdited;
  final void Function(String userId)? onAuthorTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isFocal = ref.watch(
      focalPostProvider.select((focalId) => focalId == post.id),
    );

    final authorRow = Row(
      children: [
        const CircleAvatar(radius: 12, child: Icon(Icons.person, size: 12)),
        const SizedBox(width: 8),
        Text(
          post.displayName ?? post.username,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(width: 8),
        Text(
          post.publishedAt != null && post.publishedAt != post.pinnedAt
              ? '${formatRelative(post.pinnedAt)} · published ${formatRelative(post.publishedAt!)}'
              : formatRelative(post.pinnedAt),
          style: TextStyle(fontSize: 12, color: Colors.grey[600]),
        ),
      ],
    );

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: ColoredBox(
        key: const Key('post-list-item-background'),
        color: isFocal
            ? kFocalHighlightColor.withValues(alpha: kFocalHighlightOpacity)
            : Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (onAuthorTap != null)
                GestureDetector(
                  key: const Key('author-tap-area'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onAuthorTap!(post.userId),
                  child: authorRow,
                )
              else
                authorRow,
              const SizedBox(height: 6),
              Text(post.body, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (post.image case final image?) ...[
                const SizedBox(height: 8),
                _PostListPhoto(
                  key: const Key('list-photo'),
                  image: image,
                  height: _photoHeight(context, ref),
                ),
              ],
              const SizedBox(height: 4),
              PostActionBar(post: post, onDeleted: onDeleted, onEdited: onEdited),
            ],
          ),
        ),
      ),
    );
  }

  /// The inline photo block's height: a tunable fraction of the middle-detent
  /// list viewport, itself derived from the live screen height and
  /// [PanelUxPolicy.mediumFraction] — never a fixed pixel constant, so it
  /// tracks both the tunable and the device's actual geometry.
  double _photoHeight(BuildContext context, WidgetRef ref) {
    final mediumFraction = ref.watch(
      panelUxPolicyProvider.select((policy) => policy.mediumFraction),
    );
    final listViewportHeight = MediaQuery.of(context).size.height * mediumFraction;
    return listViewportHeight * kListPhotoViewportFraction;
  }
}

/// A photo post's inline image: card-width, cover-cropped, fixed at [height]
/// regardless of load state so the card never reflows once bytes resolve. A
/// grey base paints immediately; the image paints over it once decoded (or
/// stays hidden, leaving the grey box, on a fetch error).
class _PostListPhoto extends ConsumerWidget {
  const _PostListPhoto({super.key, required this.image, required this.height});

  final SignedMedia image;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SizedBox(
      width: double.infinity,
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: Colors.grey[300]!),
          Image(
            image: ref.watch(postImageResolverProvider)(
              image,
              MediaVariant.postGrid,
            ),
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) {
              debugPrint('[media] list photo failed: $error');
              return const SizedBox.shrink();
            },
          ),
        ],
      ),
    );
  }
}
