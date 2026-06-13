enum Relationship {
  none,
  requestSent,
  requestReceived,
  friends;

  static Relationship fromJson(String value) => switch (value) {
        'none' => Relationship.none,
        'request_sent' => Relationship.requestSent,
        'request_received' => Relationship.requestReceived,
        'friends' => Relationship.friends,
        _ => throw ArgumentError('Unknown relationship: $value'),
      };

  String toJson() => switch (this) {
        Relationship.none => 'none',
        Relationship.requestSent => 'request_sent',
        Relationship.requestReceived => 'request_received',
        Relationship.friends => 'friends',
      };
}
