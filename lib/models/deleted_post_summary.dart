class DeletedPostSummary {
  const DeletedPostSummary({
    required this.id,
    required this.preview,
    required this.createdAt,
    required this.deletedAt,
    this.firstImage,
  });

  final String id;
  final String preview;
  final String? firstImage;
  final DateTime createdAt;
  final DateTime deletedAt;

  factory DeletedPostSummary.fromJson(Map<String, dynamic> json) =>
      DeletedPostSummary(
        id: json['id'] as String,
        preview: json['preview'] as String,
        firstImage: json['first_image'] as String?,
        createdAt: DateTime.parse(json['created_at'] as String),
        deletedAt: DateTime.parse(json['deleted_at'] as String),
      );
}
