import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/network/client.dart';

Future<List<Comment>> getComments(String postId) async {
  final response = await dio.get('/posts/$postId/comments');
  return (response.data as List)
      .map((e) => Comment.fromJson(e as Map<String, dynamic>))
      .toList();
}

Future<String> addComment(String postId, String body) async {
  final response = await dio.post(
    '/posts/$postId/comments',
    data: {'body': body},
  );
  return response.data['id'] as String;
}

Future<void> deleteComment(String commentId) =>
    dio.delete('/comments/$commentId');
