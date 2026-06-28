const _origin = 'https://media.joinpatina.app';
const _cdnCgi = '$_origin/cdn-cgi/image';

/// Inserts a Cloudflare image-transform segment into a master URL.
///
/// Master format: `https://media.joinpatina.app/<key>`
/// Transform format: `https://media.joinpatina.app/cdn-cgi/image/<options>/<key>`
String? _transform(String? imageUrl, String options) {
  if (imageUrl == null) return null;
  final key = imageUrl.substring('$_origin/'.length);
  return '$_cdnCgi/$options/$key';
}

/// Feed / masonry grid: natural aspect ratio, capped width.
String? postGridUrl(String? imageUrl) =>
    _transform(imageUrl, 'width=800,fit=scale-down,format=auto');

/// Square thumbnail (e.g. map marker or compact list).
String? postThumbUrl(String? imageUrl) =>
    _transform(imageUrl, 'width=256,height=256,fit=cover,format=auto');

/// Full-bleed post detail view.
String? postFullUrl(String? imageUrl) =>
    _transform(imageUrl, 'width=1200,fit=scale-down,format=auto');
