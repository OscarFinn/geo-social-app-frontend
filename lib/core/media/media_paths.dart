/// The pre-rendered image sizes a media key can be requested as. Each
/// variant is a distinct Cloudflare transform baked in at request time — the
/// client never resizes an image itself; the bytes served for a variant ARE
/// the asset for that use.
enum MediaVariant { postThumb, postGrid, postFull, avatarThumb, avatarFull }

const _origin = 'https://media.joinpatina.app';

/// Relative request path for [key] at [variant]. Production and the dev
/// placeholder tree (see `post_image_resolver.dart`) both address media by
/// this same relative path, against different roots — that's what lets the
/// placeholder resolver mirror the production directory layout on disk.
String mediaVariantPath(String key, MediaVariant variant) => switch (variant) {
      MediaVariant.postThumb =>
        'cdn-cgi/image/width=256,height=256,fit=cover,format=auto/$key',
      MediaVariant.postGrid =>
        'cdn-cgi/image/width=1024,height=1024,fit=scale-down,format=auto/$key',
      MediaVariant.postFull => key,
      MediaVariant.avatarThumb =>
        'cdn-cgi/image/width=128,height=128,fit=cover,format=auto/$key',
      MediaVariant.avatarFull =>
        'cdn-cgi/image/width=512,height=512,fit=cover,format=auto/$key',
    };

/// Production URL for [key] at [variant].
String mediaVariantUrl(String key, MediaVariant variant) =>
    '$_origin/${mediaVariantPath(key, variant)}';
