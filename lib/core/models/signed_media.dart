/// A media object key paired with a short-lived capability token. Both must
/// travel together — fetching the object sends [token] in the
/// `X-Media-Token` header; the key alone isn't enough to read it.
class SignedMedia {
  const SignedMedia({required this.key, required this.token});

  final String key;
  final String token;

  factory SignedMedia.fromJson(Map<String, dynamic> json) => SignedMedia(
        key: json['key'] as String,
        token: json['token'] as String,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SignedMedia && key == other.key && token == other.token;

  @override
  int get hashCode => Object.hash(key, token);
}
