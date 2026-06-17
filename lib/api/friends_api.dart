import '../models/friend_request_view.dart';
import '../models/relationship.dart';
import '../models/user_card.dart';
import 'package:geo_social/core/network/client.dart';

Future<List<UserCard>> getFriends() async {
  final response = await dio.get('/me/friends');
  return (response.data as List)
      .map((e) => UserCard.fromJson(e as Map<String, dynamic>))
      .toList();
}

Future<void> removeFriend(String userId) =>
    dio.delete('/me/friends/$userId');

Future<List<FriendRequestView>> getIncomingRequests() async {
  final response = await dio.get('/me/friend-requests/incoming');
  return (response.data as List)
      .map((e) => FriendRequestView.fromJson(e as Map<String, dynamic>))
      .toList();
}

Future<List<FriendRequestView>> getOutgoingRequests() async {
  final response = await dio.get('/me/friend-requests/outgoing');
  return (response.data as List)
      .map((e) => FriendRequestView.fromJson(e as Map<String, dynamic>))
      .toList();
}

Future<Relationship> sendRequest(String addresseeId) async {
  final response = await dio.post('/friend-requests', data: {
    'addressee_id': addresseeId,
  });
  return Relationship.fromJson(
      (response.data as Map<String, dynamic>)['relationship'] as String);
}

Future<void> acceptRequest(String requestId) =>
    dio.post('/friend-requests/$requestId/accept');

Future<void> deleteRequest(String requestId) =>
    dio.delete('/friend-requests/$requestId');
