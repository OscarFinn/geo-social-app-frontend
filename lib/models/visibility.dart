enum Visibility {
  public,
  friends,
  private;

  static Visibility fromJson(String value) => switch (value) {
        'public' => Visibility.public,
        'friends' => Visibility.friends,
        'private' => Visibility.private,
        _ => throw ArgumentError('Unknown visibility: $value'),
      };

  String toJson() => switch (this) {
        Visibility.public => 'public',
        Visibility.friends => 'friends',
        Visibility.private => 'private',
      };
}
