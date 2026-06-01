class PostStats {
  const PostStats({
    required this.postId,
    required this.upvotes,
    required this.downvotes,
    required this.commentCount,
    this.userVote,
    this.optimisticVote = 0,
  });

  final String postId;
  final int upvotes;
  final int downvotes;
  final int commentCount;
  final String? userVote;
  final int optimisticVote;

  int get score => upvotes - downvotes + optimisticVote;

  static const _unset = Object();

  PostStats copyWith({Object? userVote = _unset, int? optimisticVote, int? commentCount}) => PostStats(
        postId: postId,
        upvotes: upvotes,
        downvotes: downvotes,
        commentCount: commentCount ?? this.commentCount,
        optimisticVote: optimisticVote ?? this.optimisticVote,
        userVote: identical(userVote, _unset) ? this.userVote : userVote as String?,
      );

  factory PostStats.fromJson(Map<String, dynamic> json) => PostStats(
        postId: json['post_id'] as String,
        upvotes: json['upvotes'] as int,
        downvotes: json['downvotes'] as int,
        commentCount: json['comment_count'] as int,
        userVote: json['user_vote'] as String?,
      );

  static PostStats fromPostJson(Map<String, dynamic> json) => PostStats(
        postId: json['id'] as String,
        upvotes: json['upvotes'] as int,
        downvotes: json['downvotes'] as int,
        commentCount: json['comment_count'] as int,
        userVote: json['user_vote'] as String?,
      );
}
