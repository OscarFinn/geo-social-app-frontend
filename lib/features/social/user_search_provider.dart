import 'package:flutter_riverpod/flutter_riverpod.dart';

import './user_card.dart';
import './user_profile_provider.dart';

class UserSearchNotifier extends AsyncNotifier<List<UserCard>> {
  UserSearchNotifier(this._query);
  final String _query;

  @override
  Future<List<UserCard>> build() async {
    if (_query.trim().isEmpty) return const [];
    return ref.read(usersApiProvider).searchUsers(_query);
  }
}

final userSearchProvider = AsyncNotifierProvider.autoDispose
    .family<UserSearchNotifier, List<UserCard>, String>(
      (q) => UserSearchNotifier(q),
      name: 'userSearch',
    );
