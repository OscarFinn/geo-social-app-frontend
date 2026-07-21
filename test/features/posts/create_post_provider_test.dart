import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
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
  SignedMedia? image,
}) => Post(
  id: id,
  userId: 'u1',
  username: 'alice',
  body: body,
  lat: lat,
  lng: lng,
  postType: image != null ? PostType.camera : PostType.textOnly,
  visibility: visibility,
  pinnedAt: DateTime(2024, 1, 1),
  isFriend: false,
  image: image,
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
  ResizeImageFn? resizeFn,
  RequestUploadUrlFn? requestUrlFn,
  PutBytesFn? putBytesFn,
}) {
  final c = ProviderContainer(
    overrides: [
      createPostFnProvider.overrideWithValue(
        createFn ??
            ({
              required body,
              required lat,
              required lng,
              required visibility,
              required publish,
              postType = PostType.textOnly,
              imageKey,
            }) async => 'new-id',
      ),
      editPostFnProvider.overrideWithValue(
        editFn ?? (id, {body, visibility}) async {},
      ),
      publishPostFnProvider.overrideWithValue(pubFn ?? (id) async => id),
      resizeImageProvider.overrideWithValue(
        resizeFn ?? (_) async => Uint8List(0),
      ),
      requestUploadUrlProvider.overrideWithValue(
        requestUrlFn ??
            ({
              required kind,
              required contentType,
              required contentLength,
            }) async => (
              uploadUrl: 'https://r2.example.com/upload',
              key: 'posts/key.webp',
            ),
      ),
      putBytesProvider.overrideWithValue(
        putBytesFn ?? (url, bytes, contentType) async {},
      ),
      draftsApiProvider.overrideWith((ref) => _FakeDraftsApi()),
    ],
  );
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
      final draft = _post(
        body: 'draft',
        lat: 51.6,
        lng: -0.2,
        visibility: Visibility.private,
      );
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
    test(
      'calls createPostFn with publish:false and correct args, then clears',
      () async {
        Map<String, dynamic>? captured;
        final c = _setup(
          createFn:
              ({
                required body,
                required lat,
                required lng,
                required visibility,
                required publish,
                postType = PostType.textOnly,
                imageKey,
              }) async {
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
      },
    );

    test('location-only save (empty body) still calls createPostFn', () async {
      var called = false;
      final c = _setup(
        createFn:
            ({
              required body,
              required lat,
              required lng,
              required visibility,
              required publish,
              postType = PostType.textOnly,
              imageKey,
            }) async {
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
        createFn:
            ({
              required body,
              required lat,
              required lng,
              required visibility,
              required publish,
              postType = PostType.textOnly,
              imageKey,
            }) async => throw Exception('network'),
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
        editFn: (id, {body, visibility}) async {
          editCalled = true;
        },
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

    test(
      'calls editPostFn only for changed fields (visibility only)',
      () async {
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
      },
    );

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
        editFn: (id, {body, visibility}) async =>
            throw Exception('server error'),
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
        createFn:
            ({
              required body,
              required lat,
              required lng,
              required visibility,
              required publish,
              postType = PostType.textOnly,
              imageKey,
            }) async {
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
        createFn:
            ({
              required body,
              required lat,
              required lng,
              required visibility,
              required publish,
              postType = PostType.textOnly,
              imageKey,
            }) async => throw Exception('fail'),
      );
      final n = c.read(createPostProvider.notifier);
      n.beginCreate();
      n.commitPin(51.5, -0.1);
      await expectLater(n.publish(), throwsException);
      expect(c.read(createPostProvider).submitting, false);
      expect(c.read(createPostProvider).active, true);
    });
  });

  // ── Photo state ───────────────────────────────────────────────────────────

  group('CreatePostState — photo defaults', () {
    test('photo is null and photoCleared is false in default state', () {
      const s = CreatePostState();
      expect(s.photo, isNull);
      expect(s.photoCleared, false);
      expect(s.postType, PostType.textOnly);
    });
  });

  group('CreatePostState — equality and copyWith with photo', () {
    test('equality holds when photo paths match', () {
      final file = XFile('path.jpg');
      final a = CreatePostState(active: true, photo: file);
      final b = CreatePostState(active: true, photo: XFile('path.jpg'));
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('differs when photo paths differ', () {
      final a = CreatePostState(active: true, photo: XFile('a.jpg'));
      final b = CreatePostState(active: true, photo: XFile('b.jpg'));
      expect(a == b, false);
    });

    test('copyWith can set a photo', () {
      const s = CreatePostState(active: true);
      final file = XFile('photo.jpg');
      final s2 = s.copyWith(photo: file);
      expect(s2.photo?.path, 'photo.jpg');
    });

    test('copyWith can clear a photo by passing clearPhoto: true', () {
      final s = CreatePostState(active: true, photo: XFile('photo.jpg'));
      final s2 = s.copyWith(clearPhoto: true);
      expect(s2.photo, isNull);
    });

    test('copyWith without clearPhoto preserves existing photo', () {
      final file = XFile('photo.jpg');
      final s = CreatePostState(active: true, photo: file);
      final s2 = s.copyWith(body: 'hi');
      expect(s2.photo?.path, 'photo.jpg');
    });

    test('photoCleared true vs false differs in equality', () {
      const a = CreatePostState(active: true, photoCleared: false);
      const b = CreatePostState(active: true, photoCleared: true);
      expect(a == b, false);
    });
  });

  group('CreatePostState — postType derived from photo', () {
    test('no photo → textOnly', () {
      expect(const CreatePostState().postType, PostType.textOnly);
    });

    test('photo set → camera', () {
      final s = CreatePostState(active: true, photo: XFile('x.jpg'));
      expect(s.postType, PostType.camera);
    });
  });

  group('setPhoto', () {
    test('sets photo while active on fresh create', () {
      final c = _setup();
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).setPhoto(XFile('img.jpg'));
      expect(c.read(createPostProvider).photo?.path, 'img.jpg');
    });

    test('is a no-op when inactive', () {
      final c = _setup();
      c.read(createPostProvider.notifier).setPhoto(XFile('img.jpg'));
      expect(c.read(createPostProvider).photo, isNull);
    });

    test('is a no-op when editing a draft (location + photo locked)', () {
      final draft = _post();
      final c = _setup();
      c.read(createPostProvider.notifier).beginEdit(draft);
      c.read(createPostProvider.notifier).setPhoto(XFile('img.jpg'));
      expect(c.read(createPostProvider).photo, isNull);
    });

    test('allows swapping photo on fresh create', () {
      final c = _setup();
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).setPhoto(XFile('first.jpg'));
      c.read(createPostProvider.notifier).setPhoto(XFile('second.jpg'));
      expect(c.read(createPostProvider).photo?.path, 'second.jpg');
    });
  });

  group('clearPhoto', () {
    test('clears local photo on fresh compose', () {
      final c = _setup();
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).setPhoto(XFile('img.jpg'));
      c.read(createPostProvider.notifier).clearPhoto();
      final s = c.read(createPostProvider);
      expect(s.photo, isNull);
      expect(s.photoCleared, false);
    });

    test('sets photoCleared when editing a draft with an existing image', () {
      final draft = _post(
        image: const SignedMedia(key: 'posts/key.webp', token: 'tok'),
      );
      final c = _setup();
      c.read(createPostProvider.notifier).beginEdit(draft);
      c.read(createPostProvider.notifier).clearPhoto();
      final s = c.read(createPostProvider);
      expect(s.photo, isNull);
      expect(s.photoCleared, true);
    });

    test('is a no-op when inactive', () {
      final c = _setup();
      c.read(createPostProvider.notifier).clearPhoto();
      final s = c.read(createPostProvider);
      expect(s.photo, isNull);
      expect(s.photoCleared, false);
    });
  });

  group('cancel clears photo state', () {
    test('clears photo and photoCleared on cancel', () {
      final c = _setup();
      c.read(createPostProvider.notifier).beginCreate();
      c.read(createPostProvider.notifier).setPhoto(XFile('img.jpg'));
      c.read(createPostProvider.notifier).cancel();
      final s = c.read(createPostProvider);
      expect(s.photo, isNull);
      expect(s.photoCleared, false);
    });
  });

  group('beginEdit does not set photo from draft', () {
    test('photo is null after beginEdit even if draft has an image', () {
      final draft = _post(
        image: const SignedMedia(key: 'posts/key.webp', token: 'tok'),
      );
      final c = _setup();
      c.read(createPostProvider.notifier).beginEdit(draft);
      expect(c.read(createPostProvider).photo, isNull);
      expect(c.read(createPostProvider).photoCleared, false);
    });
  });

  // ── Upload pipeline ───────────────────────────────────────────────────────

  group('saveDraft — fresh create with photo', () {
    test(
      'resizes, uploads, then calls createPostFn with imageKey and postType: camera',
      () async {
        final resizedBytes = Uint8List.fromList([1, 2, 3]);
        String? capturedResizePath;
        String? capturedPutUrl;
        Map<String, dynamic>? capturedCreate;

        final c = _setup(
          resizeFn: (path) async {
            capturedResizePath = path;
            return resizedBytes;
          },
          requestUrlFn:
              ({
                required kind,
                required contentType,
                required contentLength,
              }) async {
                return (uploadUrl: 'https://r2.upload', key: 'posts/abc.webp');
              },
          putBytesFn: (url, bytes, ct) async {
            capturedPutUrl = url;
          },
          createFn:
              ({
                required body,
                required lat,
                required lng,
                required visibility,
                required publish,
                postType = PostType.textOnly,
                imageKey,
              }) async {
                capturedCreate = {
                  'body': body,
                  'postType': postType,
                  'imageKey': imageKey,
                  'publish': publish,
                };
                return 'new-id';
              },
        );

        final n = c.read(createPostProvider.notifier);
        n.beginCreate();
        n.commitPin(51.5, -0.1);
        n.setBody('photo post');
        n.setPhoto(XFile('captured.jpg'));
        await n.saveDraft();

        expect(capturedResizePath, 'captured.jpg');
        expect(capturedPutUrl, 'https://r2.upload');
        expect(capturedCreate!['postType'], PostType.camera);
        expect(capturedCreate!['imageKey'], 'posts/abc.webp');
        expect(capturedCreate!['publish'], false);
        expect(c.read(createPostProvider).active, false);
      },
    );

    test('no resize or upload when there is no photo', () async {
      var resizeCalled = false;
      final c = _setup(
        resizeFn: (_) async {
          resizeCalled = true;
          return Uint8List(0);
        },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginCreate();
      n.commitPin(51.5, -0.1);
      await n.saveDraft();
      expect(resizeCalled, false);
    });

    test('rethrows and resets submitting when resize fails', () async {
      final c = _setup(
        resizeFn: (_) async => throw Exception('compress error'),
      );
      final n = c.read(createPostProvider.notifier);
      n.beginCreate();
      n.commitPin(51.5, -0.1);
      n.setPhoto(XFile('img.jpg'));
      await expectLater(n.saveDraft(), throwsException);
      expect(c.read(createPostProvider).submitting, false);
      expect(c.read(createPostProvider).active, true);
    });
  });

  group('publish — fresh create with photo', () {
    test(
      'resizes, uploads, then calls createPostFn with publish:true',
      () async {
        bool? publishFlag;
        PostType? capturedType;

        final c = _setup(
          createFn:
              ({
                required body,
                required lat,
                required lng,
                required visibility,
                required publish,
                postType = PostType.textOnly,
                imageKey,
              }) async {
                publishFlag = publish;
                capturedType = postType;
                return 'new-id';
              },
        );
        final n = c.read(createPostProvider.notifier);
        n.beginCreate();
        n.commitPin(51.5, -0.1);
        n.setBody('hello');
        n.setPhoto(XFile('img.jpg'));
        await n.publish();

        expect(publishFlag, true);
        expect(capturedType, PostType.camera);
      },
    );
  });

  group('saveDraft — edit draft with photoCleared', () {
    // EditPostRequest is spec'd as {body?, visibility?} only — there is no
    // field to persist an image removal, so a photo-only clear has nothing
    // to send and must not fabricate an edit call.
    test(
      'does not call editPostFn for a photo-only clear (no field exists to send it)',
      () async {
        var editCalled = false;
        final draft = _post(
          image: const SignedMedia(key: 'posts/old.webp', token: 'tok'),
        );
        final c = _setup(
          editFn: (id, {body, visibility}) async {
            editCalled = true;
          },
        );
        final n = c.read(createPostProvider.notifier);
        n.beginEdit(draft);
        n.clearPhoto();
        await n.saveDraft();

        expect(editCalled, false);
        expect(c.read(createPostProvider).active, false);
      },
    );

    test(
      'does not call editPostFn when photo not cleared and no other changes',
      () async {
        var editCalled = false;
        final draft = _post(
          image: const SignedMedia(key: 'posts/old.webp', token: 'tok'),
        );
        final c = _setup(
          editFn: (id, {body, visibility}) async {
            editCalled = true;
          },
        );
        final n = c.read(createPostProvider.notifier);
        n.beginEdit(draft);
        // No changes at all.
        await n.saveDraft();
        expect(editCalled, false);
      },
    );
  });

  group('publish — edit draft', () {
    test('diffs, then calls publishPostFn, then clears', () async {
      final calls = <String>[];
      final draft = _post(body: 'old');
      final c = _setup(
        editFn: (id, {body, visibility}) async => calls.add('edit'),
        pubFn: (id) async {
          calls.add('publish');
          return id;
        },
      );
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      n.setBody('new');
      await n.publish();

      expect(calls, ['edit', 'publish']);
      expect(c.read(createPostProvider).active, false);
    });

    test(
      'skips editPostFn when nothing changed, still calls publishPostFn',
      () async {
        final calls = <String>[];
        final draft = _post(body: 'same');
        final c = _setup(
          editFn: (id, {body, visibility}) async => calls.add('edit'),
          pubFn: (id) async {
            calls.add('publish');
            return id;
          },
        );
        final n = c.read(createPostProvider.notifier);
        n.beginEdit(draft);
        // No changes.
        await n.publish();

        expect(calls, ['publish']);
      },
    );

    test('resets submitting and rethrows when publishPostFn fails', () async {
      final draft = _post();
      final c = _setup(pubFn: (id) async => throw Exception('publish failed'));
      final n = c.read(createPostProvider.notifier);
      n.beginEdit(draft);
      await expectLater(n.publish(), throwsException);
      expect(c.read(createPostProvider).submitting, false);
      expect(c.read(createPostProvider).active, true);
    });
  });
}
