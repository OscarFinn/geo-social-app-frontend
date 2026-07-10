class MapCodecException implements Exception {
  const MapCodecException(this.message, [this.offset]);
  final String message;
  final int? offset;

  @override
  String toString() =>
      'MapCodecException($message${offset != null ? ' at byte $offset' : ''})';
}
