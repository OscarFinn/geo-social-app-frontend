/// The pre-rendered image sizes a media key can be requested as. Each
/// variant is a distinct transform the media worker bakes in at request
/// time — the client never resizes an image itself; the bytes served for a
/// variant ARE the asset for that use.
enum MediaVariant { postThumb, postGrid, postFull, avatarThumb, avatarFull }

const _origin = 'https://media.joinpatina.app';

/// The wire name each transform variant is requested by, under the worker's
/// `v/<name>/<key>` route. The only definition of these names — the worker
/// owns the matching transform table, and any test expectation derives from
/// this map rather than repeating a literal. [MediaVariant.postFull] has no
/// entry: it addresses the bare key, never a `v/` path.
const Map<MediaVariant, String> mediaVariantWireNames = {
  MediaVariant.postThumb: 'thumb',
  MediaVariant.postGrid: 'grid',
  MediaVariant.avatarThumb: 'avatar-thumb',
  MediaVariant.avatarFull: 'avatar-full',
};

/// Relative request path for [key] at [variant]. Production and the dev
/// placeholder tree (see `post_image_resolver.dart`) both address media by
/// this same relative path, against different roots — that's what lets the
/// placeholder resolver mirror the production directory layout on disk.
String mediaVariantPath(String key, MediaVariant variant) {
  final wireName = mediaVariantWireNames[variant];
  return wireName == null ? key : 'v/$wireName/$key';
}

/// Production URL for [key] at [variant].
String mediaVariantUrl(String key, MediaVariant variant) =>
    '$_origin/${mediaVariantPath(key, variant)}';
