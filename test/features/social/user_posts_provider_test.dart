import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/features/social/user_card.dart';
import 'package:geo_social/features/social/user_profile.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/social/user_profile_provider.dart';
import 'package:geo_social/features/social/user_posts_provider.dart';

// ── Constants ─────────────────────────────────────────────────────────────────

const _kUserId = 'user1';
const _kUserLat = 51.5;
const _kUserLng = -0.1;

// 167 m north of user — within 500 m
const _kNearLat = 51.5015;
const _kNearLng = -0.1;

// 1.1 km north of user — beyond 500 m
const _kFarLat = 51.510;
const _kFarLng = -0.1;

// ── Helpers ───────────────────────────────────────────────────────────────────

Position _pos(double lat, double lng) => Position(
      latitude: lat,
      longitude: lng,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

Post _post(String id, double lat, double lng) => Post(
      id: id,
      userId: _kUserId,
      username: 'alice',
      body: 'body',
      lat: lat,
      lng: lng,
      postType: PostType.textOnly,
      visibility: Visibility.public,
      pinnedAt: DateTime(2026, 1, 1),
      isFriend: false,
    );

class _FakeUsersApi implements UsersApi {
  _FakeUsersApi(this._posts);
  final List<Post> _posts;

  @override
  Future<List<UserCard>> searchUsers(String q) async => [];

  @override
  Future<UserProfile> getUser(String id) async => throw UnimplementedError();

  @override
  Future<(List<Post>, Map<String, PostStats>)> getUserPosts(
    String id, {
    required double lat,
    required double lng,
    int limit = 50,
    int offset = 0,
  }) async =>
      (_posts, <String, PostStats>{});
}

({
  ProviderContainer container,
  StreamController<Position> gps,
}) _setup(List<Post> posts) {
  final gps = StreamController<Position>.broadcast();
  final container = ProviderContainer(overrides: [
    locationProvider.overrideWith((ref) => gps.stream),
    usersApiProvider.overrideWithValue(_FakeUsersApi(posts)),
  ]);
  addTearDown(container.dispose);
  addTearDown(gps.close);
  container.listen(locationProvider, (_, _) {}, fireImmediately: true);
  return (container: container, gps: gps);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('userPostsProvider', () {
    test('in-range posts appear before out-of-range posts', () async {
      final near = _post('p_near', _kNearLat, _kNearLng);
      final far = _post('p_far', _kFarLat, _kFarLng);
      // API returns far first; provider should re-sort.
      final (:container, :gps) = _setup([far, near]);

      gps.add(_pos(_kUserLat, _kUserLng));
      await pumpEventQueue();

      final sub = container.listen(
          userPostsProvider(_kUserId), (_, _) {},
          fireImmediately: true);
      await pumpEventQueue();

      final result = container.read(userPostsProvider(_kUserId)).value!;
      expect(result, hasLength(2));
      expect(result.first.id, 'p_near');
      expect(result.last.id, 'p_far');
      sub.close();
    });

    test('all in-range posts preserve their relative order', () async {
      final a = _post('a', _kNearLat, _kNearLng);
      final b = _post('b', _kNearLat + 0.001, _kNearLng);
      final (:container, :gps) = _setup([a, b]);

      gps.add(_pos(_kUserLat, _kUserLng));
      await pumpEventQueue();

      final sub = container.listen(
          userPostsProvider(_kUserId), (_, _) {},
          fireImmediately: true);
      await pumpEventQueue();

      final result = container.read(userPostsProvider(_kUserId)).value!;
      expect(result.map((p) => p.id), orderedEquals(['a', 'b']));
      sub.close();
    });

    test('returns empty when location is unavailable', () async {
      final container = ProviderContainer(overrides: [
        locationProvider.overrideWith(
            (ref) => const Stream.empty()),
        usersApiProvider
            .overrideWithValue(_FakeUsersApi([_post('p1', 51.5, -0.1)])),
      ]);
      addTearDown(container.dispose);
      await pumpEventQueue();

      final sub = container.listen(
          userPostsProvider(_kUserId), (_, _) {},
          fireImmediately: true);
      await pumpEventQueue();

      final result = container.read(userPostsProvider(_kUserId)).value!;
      expect(result, isEmpty);
      sub.close();
    });
  });
}
