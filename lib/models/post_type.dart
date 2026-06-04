enum PostType {
  camera,
  album,
  textOnly;

  static PostType fromJson(String value) => switch (value) {
        'camera' => PostType.camera,
        'album' => PostType.album,
        'text_only' => PostType.textOnly,
        _ => throw ArgumentError('Unknown post_type: $value'),
      };

  String toJson() => switch (this) {
        PostType.camera => 'camera',
        PostType.album => 'album',
        PostType.textOnly => 'text_only',
      };
}
