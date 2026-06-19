import 'package:flutter_riverpod/flutter_riverpod.dart';

import './relationship.dart';
import './friend_graph_provider.dart';

// Pure derivation — answers relationship from the held graph with zero network.
// autoDispose so per-user instances clean up when no screen needs them.
final relationshipProvider =
    Provider.autoDispose.family<Relationship, String>((ref, userId) {
  final graph = ref.watch(
    friendGraphProvider.select((async) => async.value),
  );
  if (graph == null) return Relationship.none;
  if (graph.friends.any((u) => u.id == userId)) return Relationship.friends;
  if (graph.outgoing.any((r) => r.user.id == userId)) {
    return Relationship.requestSent;
  }
  if (graph.incoming.any((r) => r.user.id == userId)) {
    return Relationship.requestReceived;
  }
  return Relationship.none;
});
