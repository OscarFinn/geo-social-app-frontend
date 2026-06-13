import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/me_api.dart' as me_api;
import '../../models/me_profile.dart';

abstract class MeApi {
  Future<MeProfile> getMe();
  Future<MeProfile> updateMe({
    String? displayName,
    String? bio,
    String? avatarUrl,
  });
}

class _HttpMeApi implements MeApi {
  @override
  Future<MeProfile> getMe() => me_api.getMe();

  @override
  Future<MeProfile> updateMe({
    String? displayName,
    String? bio,
    String? avatarUrl,
  }) =>
      me_api.updateMe(
          displayName: displayName, bio: bio, avatarUrl: avatarUrl);
}

// Kept-alive — session singleton.
final meApiProvider = Provider<MeApi>(
  (ref) => _HttpMeApi(),
  name: 'meApi',
);

class MeProfileNotifier extends AsyncNotifier<MeProfile> {
  @override
  Future<MeProfile> build() => ref.read(meApiProvider).getMe();

  Future<void> updateProfile({
    String? displayName,
    String? bio,
    String? avatarUrl,
  }) async {
    final updated = await ref.read(meApiProvider).updateMe(
          displayName: displayName,
          bio: bio,
          avatarUrl: avatarUrl,
        );
    if (state.value == updated) return;
    state = AsyncValue.data(updated);
  }
}

// Kept-alive — session singleton (no autoDispose).
final meProfileProvider =
    AsyncNotifierProvider<MeProfileNotifier, MeProfile>(
  MeProfileNotifier.new,
  name: 'meProfile',
);
