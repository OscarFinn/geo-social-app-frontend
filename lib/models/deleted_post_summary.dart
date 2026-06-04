class DeletedPostSummary {
  const DeletedPostSummary({
    required this.id,
    required this.preview,
    required this.pinnedAt,
    required this.deletedAt,
    this.firstImage,
  });

  final String id;
  final String preview;
  final String? firstImage;
  final DateTime pinnedAt;
  final DateTime deletedAt;

  factory DeletedPostSummary.fromJson(Map<String, dynamic> json) =>
      DeletedPostSummary(
        id: json['id'] as String,
        preview: json['preview'] as String,
        firstImage: json['first_image'] as String?,
        pinnedAt: DateTime.parse(json['pinned_at'] as String),
        deletedAt: DateTime.parse(json['deleted_at'] as String),
      );
}
