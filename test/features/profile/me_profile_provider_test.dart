import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/features/profile/me_profile.dart';
import 'package:geo_social/features/profile/me_profile_provider.dart';

MeProfile _profile({
  String id = 'u1',
  String username = 'alice',
  String email = 'alice@example.com',
  String? displayName,
  String? bio,
  int friendCount = 0,
  int postCount = 0,
}) =>
    MeProfile(
      id: id,
      username: username,
      email: email,
      displayName: displayName,
      friendCount: friendCount,
      postCount: postCount,
      createdAt: DateTime(2026, 1, 1),
    );

class _FakeMeApi implements MeApi {
  _FakeMeApi({required MeProfile profile}) : _profile = profile;

  MeProfile _profile;

  @override
  Future<MeProfile> getMe() async => _profile;

  @override
  Future<MeProfile> updateMe({
    String? displayName,
    String? bio,
    String? avatarKey,
  }) async {
    _profile = MeProfile(
      id: _profile.id,
      username: _profile.username,
      email: _profile.email,
      displayName: displayName ?? _profile.displayName,
      bio: bio ?? _profile.bio,
      avatar: avatarKey != null
          ? SignedMedia(key: avatarKey, token: 'test-token')
          : _profile.avatar,
      friendCount: _profile.friendCount,
      postCount: _profile.postCount,
      createdAt: _profile.createdAt,
    );
    return _profile;
  }
}

ProviderContainer _containerWith(_FakeMeApi api) => ProviderContainer(
      overrides: [meApiProvider.overrideWithValue(api)],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('meProfileProvider', () {
    test('build loads the profile from the api', () async {
      final container =
          _containerWith(_FakeMeApi(profile: _profile(username: 'alice')));
      addTearDown(container.dispose);

      final profile = await container.read(meProfileProvider.future);

      expect(profile.username, 'alice');
    });

    test('updateProfile sets state from the server response', () async {
      final container =
          _containerWith(_FakeMeApi(profile: _profile(displayName: null)));
      addTearDown(container.dispose);

      await container.read(meProfileProvider.future);
      await container
          .read(meProfileProvider.notifier)
          .updateProfile(displayName: 'Alice Smith');

      final profile = container.read(meProfileProvider).value!;
      expect(profile.displayName, 'Alice Smith');
    });

    test('updateProfile does not emit when profile is unchanged', () async {
      final initial = _profile(displayName: 'Alice');
      final container = _containerWith(_FakeMeApi(profile: initial));
      addTearDown(container.dispose);

      await container.read(meProfileProvider.future);
      final before = container.read(meProfileProvider).value!;

      // Update with the same value the fake returns unchanged
      await container
          .read(meProfileProvider.notifier)
          .updateProfile(displayName: 'Alice');

      final after = container.read(meProfileProvider).value!;
      expect(identical(before, after), isTrue);
    });
  });
}
