import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import 'package:geo_social/features/profile/drafts_provider.dart';

// ── Helpers ───────────────────────────────────────────────────────────────────

Post _post({
  String id = 'p1',
  String body = 'hello',
  double lat = 51.5,
  double lng = -0.1,
  Visibility visibility = Visibility.public,
}) =>
    Post(
      id: id,
      userId: 'u1',
      username: 'alice',
      body: body,
      lat: lat,
      lng: lng,
      postType: PostType.textOnly,
      visibility: visibility,
      pinnedAt: DateTime(2024, 1, 1),
      isFriend: false,
    );

class _FakeDraftsApi implements DraftsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getDrafts() async =>
      (<Post>[], <String, PostStats>{});
  @override
  Future<String> publishPost(String id) async => id;
  @override
  Future<void> deletePost(String id) async {}
}

ProviderContainer _setup({
  CreatePostFn? createFn,
  EditPostFn? editFn,
  PublishPostFn? pubFn,
}) {
  final c = ProviderContainer(overrides: [
    createPostFnProvider.overrideWithValue(
      createFn ??
          ({required body, required lat, required lng, required visibility, required publish}) async =>
              'new-id',
    ),
    editPostFnProvider.overrideWithValue(
      editFn ?? (id, {body, visibility}) async {},
    ),
    publishPostFnProvider.overrideWithValue(
      pubFn ?? (id) async => id,
    ),
    draftsApiProvider.overrideWith((ref) => _FakeDraftsApi()),
  ]);
  addTearDown(c.dispose);
  return c;
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  group('CreatePostState', () {
    test('default state is inactive with blank content', () {
      const s = CreatePostState();
      expect(s.active, false);
      expect(s.originalDraft, null);
      expect(s.lat, null);
      expect(s.lng, null);
      expect(s.body, '');
      expect(s.visibility, Visibility.public);
      expect(s.draftId, null);
      expect(s.submitting, false);
    });

    test('equality holds when all fields match', () {
      final post = _post();
      final a = CreatePostState(
        active: true,
        originalDraft: post,
        lat: 1.0,
        lng: 2.0,
        body: 'hi',
        visibility: Visibility.private,
        originalBody: 'hi',
        originalVisibility: Visibility.private,
        submitting: true,
      );
      final b = a.copyWith();
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('differs when any field changes', () {
      const a = CreatePostState(active: true, body: 'a');
      const b = CreatePostState(active: true, body: 'b');
      expect(a == b, false);
    });
  });

  group('beginCreate', () {
    test('sets active=true and resets all fields', () {
      final c = _setup();
      // Start from a non-default state.
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).commitPin(51.5, -0.1);
      c.read(createPostProvider.notifier).setBody('draft text');
      // Re-enter create — everything resets.
      c.read(createPostProvider.notifier).beginCreate();
      final s = c.read(createPostProvider);
      expect(s.active, true);
      expect(s.lat, null);
      expect(s.body, '');
      expect(s.originalDraft, null);
    });
  });

  group('beginEdit', () {
    test('seeds state from the draft post', () {
      final draft = _post(body: 'draft', lat: 51.6, lng: -0.2, visibility: Visibility.private);
      final c = _setup();
      c.read(createPostProvider.notifier).beginEdit(draft);
      final s = c.read(createPostProvider);
      expect(s.active, true);
      expect(s.originalDraft, draft);
      expect(s.draftId, 'p1');
      expect(s.lat, 51.6);
      expect(s.lng, -0.2);
      expect(s.body, 'draft');
      expect(s.visibility, Visibility.private);
      expect(s.originalBody, 'draft');
      expect(s.originalVisibility, Visibility.private);
    });
  });

  group('commitPin', () {
    test('records coords during a fresh create', () {
      final c = _setup();
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).commitPin(51.5, -0.1);
      final s = c.read(createPostProvider);
      expect(s.lat, 51.5);
      expect(s.lng, -0.1);
    });

    test('is a no-op when editing a draft (location locked)', () {
      final draft = _post(lat: 51.6, lng: -0.2);
      final c = _setup();
      c.read(createPostProvider.notifier).beginEdit(draft);
      c.read(createPostProvider.notifier).commitPin(99.9, 99.9);
      final s = c.read(createPostProvider);
      expect(s.lat, 51.6);
      expect(s.lng, -0.2);
    });

    test('is a no-op when inactive', () {
      final c = _setup();
      c.read(createPostProvider.notifier).commitPin(51.5, -0.1);
      expect(c.read(createPostProvider).lat, null);
    });
  });

  group('setBody / setVisibility guards', () {
    test('setBody updates state while active', () {
      final c = _setup();
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).setBody('new body');
      expect(c.read(createPostProvider).body, 'new body');
    });

    test('setBody is a no-op when inactive', () {
      final c = _setup();
      c.read(createPostProvider.notifier).setBody('ignored');
      expect(c.read(createPostProvider).body, '');
    });

    test('setBody is a no-op after cancel', () {
      final c = _setup();
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).cancel();
      c.read(createPostProvider.notifier).setBody('stale');
      expect(c.read(createPostProvider).body, '');
    });

    test('setVisibility updates state while active', () {
      final c = _setup();
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).setVisibility(Visibility.private);
      expect(c.read(createPostProvider).visibility, Visibility.private);
    });

    test('setVisibility is a no-op when inactive', () {
      final c = _setup();
      c.read(createPostProvider.notifier).setVisibility(Visibility.private);
      expect(c.read(createPostProvider).visibility, Visibility.public);
    });
  });

  group('cancel', () {
    test('clears all state back to the default', () {
      final c = _setup();
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).commitPin(51.5, -0.1);
      c.read(createPostProvider.notifier).setBody('text');
      c.read(createPostProvider.notifier).cancel();
      final s = c.read(createPostProvider);
      expect(s.active, false);
      expect(s.lat, null);
      expect(s.body, '');
    });
  });

  group('saveDraft — fresh create', () {
    test('calls createPostFn with publish:false and correct args, then clears', () async {
      Map<String, dynamic>? captured;
      final c = _setup(
        createFn: ({required body, required lat, required lng, required visibility, required publish}) async {
          captured = {
            'body': body,
            'lat': lat,
            'lng': lng,
            'visibility': visibility,
            'publish': publish,
          };
          return 'new-id';
        },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginCreate();
      n.commitPin(51.5, -0.1);
      n.setBody('my post');
      n.setVisibility(Visibility.private);
      await n.saveDraft();

      expect(captured, isNotNull);
      expect(captured!['body'], 'my post');
      expect(captured!['lat'], 51.5);
      expect(captured!['lng'], -0.1);
      expect(captured!['visibility'], Visibility.private);
      expect(captured!['publish'], false);
      // State is cleared after success.
      expect(c.read(createPostProvider).active, false);
    });

    test('location-only save (empty body) still calls createPostFn', () async {
      var called = false;
      final c = _setup(
        createFn: ({required body, required lat, required lng, required visibility, required publish}) async {
          called = true;
          return 'new-id';
        },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginCreate();
      n.commitPin(51.5, -0.1);
      // body stays ''
      await n.saveDraft();
      expect(called, true);
      expect(c.read(createPostProvider).active, false);
    });

    test('resets submitting and rethrows on API error', () async {
      final c = _setup(
        createFn: ({required body, required lat, required lng, required visibility, required publish}) async =>
            throw Exception('network'),
      );
      final n = c.read(createPostProvider.notifier);
      n.beginCreate();
      n.commitPin(51.5, -0.1);
      await expectLater(n.saveDraft(), throwsException);
      final s = c.read(createPostProvider);
      expect(s.submitting, false);
      // Still active so the user can retry.
      expect(s.active, true);
    });
  });

  group('saveDraft — edit draft', () {
    test('no API call when body and visibility are unchanged', () async {
      var editCalled = false;
      final draft = _post(body: 'original', visibility: Visibility.public);
      final c = _setup(
        editFn: (id, {body, visibility}) async { editCalled = true; },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      // No changes made.
      await n.saveDraft();
      expect(editCalled, false);
      expect(c.read(createPostProvider).active, false);
    });

    test('calls editPostFn only for changed fields (body only)', () async {
      Map<String, dynamic>? editArgs;
      final draft = _post(body: 'old', visibility: Visibility.public);
      final c = _setup(
        editFn: (id, {body, visibility}) async {
          editArgs = {'id': id, 'body': body, 'visibility': visibility};
        },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      n.setBody('new text');
      await n.saveDraft();

      expect(editArgs!['id'], 'p1');
      expect(editArgs!['body'], 'new text');
      expect(editArgs!['visibility'], null);
    });

    test('calls editPostFn only for changed fields (visibility only)', () async {
      Map<String, dynamic>? editArgs;
      final draft = _post(body: 'same', visibility: Visibility.public);
      final c = _setup(
        editFn: (id, {body, visibility}) async {
          editArgs = {'id': id, 'body': body, 'visibility': visibility};
        },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      n.setVisibility(Visibility.private);
      await n.saveDraft();

      expect(editArgs!['id'], 'p1');
      expect(editArgs!['body'], null);
      expect(editArgs!['visibility'], Visibility.private);
    });

    test('trims body before diffing and sending', () async {
      Map<String, dynamic>? editArgs;
      final draft = _post(body: 'trimmed');
      final c = _setup(
        editFn: (id, {body, visibility}) async {
          editArgs = {'body': body};
        },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      n.setBody('  trimmed  ');
      // After trimming, identical to original — no edit call.
      await n.saveDraft();
      expect(editArgs, null);
    });

    test('resets submitting and rethrows on API error', () async {
      final draft = _post();
      final c = _setup(
        editFn: (id, {body, visibility}) async => throw Exception('server error'),
      );
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      n.setBody('changed');
      await expectLater(n.saveDraft(), throwsException);
      expect(c.read(createPostProvider).submitting, false);
      expect(c.read(createPostProvider).active, true);
    });
  });

  group('publish — fresh create', () {
    test('calls createPostFn with publish:true then clears', () async {
      bool? publishFlag;
      final c = _setup(
        createFn: ({required body, required lat, required lng, required visibility, required publish}) async {
          publishFlag = publish;
          return 'new-id';
        },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginCreate();
      n.commitPin(51.5, -0.1);
      n.setBody('published');
      await n.publish();

      expect(publishFlag, true);
      expect(c.read(createPostProvider).active, false);
    });

    test('resets submitting and rethrows on error', () async {
      final c = _setup(
        createFn: ({required body, required lat, required lng, required visibility, required publish}) async =>
            throw Exception('fail'),
      );
      final n = c.read(createPostProvider.notifier);
      n.beginCreate();
      n.commitPin(51.5, -0.1);
      await expectLater(n.publish(), throwsException);
      expect(c.read(createPostProvider).submitting, false);
      expect(c.read(createPostProvider).active, true);
    });
  });

  group('publish — edit draft', () {
    test('diffs, then calls publishPostFn, then clears', () async {
      final calls = <String>[];
      final draft = _post(body: 'old');
      final c = _setup(
        editFn: (id, {body, visibility}) async => calls.add('edit'),
        pubFn: (id) async { calls.add('publish'); return id; },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      n.setBody('new');
      await n.publish();

      expect(calls, ['edit', 'publish']);
      expect(c.read(createPostProvider).active, false);
    });

    test('skips editPostFn when nothing changed, still calls publishPostFn', () async {
      final calls = <String>[];
      final draft = _post(body: 'same');
      final c = _setup(
        editFn: (id, {body, visibility}) async => calls.add('edit'),
        pubFn: (id) async { calls.add('publish'); return id; },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      // No changes.
      await n.publish();

      expect(calls, ['publish']);
    });

    test('resets submitting and rethrows when publishPostFn fails', () async {
      final draft = _post();
      final c = _setup(
        pubFn: (id) async => throw Exception('publish failed'),
      );
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      await expectLater(n.publish(), throwsException);
      expect(c.read(createPostProvider).submitting, false);
      expect(c.read(createPostProvider).active, true);
    });
  });
}
