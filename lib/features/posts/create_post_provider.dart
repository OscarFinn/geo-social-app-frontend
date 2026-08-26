import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/media/media_api.dart' as media_api;
import 'package:geo_social/core/media/image_resize.dart';
// seam: posts→profile — publishing a draft syncs profile's draft state.
import 'package:geo_social/features/profile/drafts_provider.dart';
import 'posts_api.dart' as posts_api;

// ── API seams ─────────────────────────────────────────────────────────────────
// Providers that inject the real API calls so tests can substitute fakes via
// ProviderContainer overrides without touching widget constructors.

typedef ComposeCreateFn =
    Future<String> Function({
      required String body,
      required double lat,
      required double lng,
      required Visibility visibility,
      required bool publish,
      PostType postType,
      String? imageKey,
    });

typedef ComposeEditFn =
    Future<void> Function(String id, {String? body, Visibility? visibility});

typedef ComposePublishFn = Future<String> Function(String id);

/// Resizes a photo file (by path) to the upload master and returns WebP bytes.
typedef MediaResizeFn = Future<Uint8List> Function(String filePath);

/// Requests a presigned upload URL from the backend.
typedef MediaUploadUrlFn =
    Future<({String uploadUrl, String key})> Function({
      required String kind,
      required String contentType,
      required int contentLength,
    });

/// PUTs bytes to a presigned R2 upload URL.
typedef MediaPutBytesFn =
    Future<void> Function(
      String uploadUrl,
      Uint8List bytes,
      String contentType,
    );

final composeCreateFnProvider = Provider<ComposeCreateFn>(
  (ref) =>
      ({
        required body,
        required lat,
        required lng,
        required visibility,
        required publish,
        postType = PostType.textOnly,
        imageKey,
      }) => posts_api.createPost(
        body: body,
        lat: lat,
        lng: lng,
        visibility: visibility,
        publish: publish,
        postType: postType,
        imageKey: imageKey,
      ),
  name: 'composeCreateFn',
);

final composeEditFnProvider = Provider<ComposeEditFn>(
  (ref) => posts_api.editPost,
  name: 'composeEditFn',
);

final composePublishFnProvider = Provider<ComposePublishFn>(
  (ref) => posts_api.publishPost,
  name: 'composePublishFn',
);

final mediaResizeFnProvider = Provider<MediaResizeFn>(
  (_) => resizeForUpload,
  name: 'mediaResizeFn',
);

final mediaUploadUrlFnProvider = Provider<MediaUploadUrlFn>(
  (_) => media_api.requestUploadUrl,
  name: 'mediaUploadUrlFn',
);

final mediaPutBytesFnProvider = Provider<MediaPutBytesFn>(
  (_) => media_api.putBytes,
  name: 'mediaPutBytesFn',
);

// ── State ─────────────────────────────────────────────────────────────────────

/// Settled state of the create-post / edit-draft surface for its whole
/// lifetime, cleared on submit or cancel.
///
/// Survives navigating between pin placement and the compose form: body and
/// visibility typed into the form are preserved when the user pops back to
/// adjust the pin.
class ComposeState {
  const ComposeState({
    this.active = false,
    this.originalDraft,
    this.lat,
    this.lng,
    this.body = '',
    this.visibility = Visibility.public,
    this.originalBody = '',
    this.originalVisibility = Visibility.public,
    this.submitting = false,
    this.photo,
    this.photoCleared = false,
  });

  /// True while the surface is open (placement or compose).
  final bool active;

  /// The original draft when editing; null for a fresh create. Carries the
  /// full [Post] so [saveDraft] can reconstruct the updated entry and the
  /// push handler can seed coordinates without a separate API lookup.
  final Post? originalDraft;

  /// Committed pin coordinate. Null until [commitPin] is called (fresh
  /// creates) or [beginEdit] copies it from the draft.
  final double? lat;
  final double? lng;

  final String body;
  final Visibility visibility;

  /// Diff baseline — [editPost] is only called when body or visibility
  /// diverges. Empty-string / public on fresh creates.
  final String originalBody;
  final Visibility originalVisibility;

  final bool submitting;

  /// Locally captured photo for a fresh compose. Always null in edit-draft
  /// (the existing image is on [originalDraft]'s `image`; only [photoCleared]
  /// tracks whether the user removed it).
  final XFile? photo;

  /// True when the user removed the existing image while editing a draft.
  /// Drives the local compose preview only — `EditPostRequest` has no field
  /// to persist an image removal, so this can't yet be saved to the server;
  /// see [saveDraft].
  final bool photoCleared;

  /// Non-null only while editing a draft.
  String? get draftId => originalDraft?.id;

  PostType get postType => photo != null ? PostType.camera : PostType.textOnly;

  // Sentinel lets copyWith distinguish "pass null" from "omit photo".
  static const _absent = Object();

  ComposeState copyWith({
    bool? active,
    Post? originalDraft,
    double? lat,
    double? lng,
    String? body,
    Visibility? visibility,
    String? originalBody,
    Visibility? originalVisibility,
    bool? submitting,
    Object? photo = _absent,
    bool? photoCleared,
    bool clearPhoto = false,
  }) => ComposeState(
    active: active ?? this.active,
    originalDraft: originalDraft ?? this.originalDraft,
    lat: lat ?? this.lat,
    lng: lng ?? this.lng,
    body: body ?? this.body,
    visibility: visibility ?? this.visibility,
    originalBody: originalBody ?? this.originalBody,
    originalVisibility: originalVisibility ?? this.originalVisibility,
    submitting: submitting ?? this.submitting,
    photo: clearPhoto
        ? null
        : (identical(photo, _absent) ? this.photo : photo as XFile?),
    photoCleared: photoCleared ?? this.photoCleared,
  );

  @override
  bool operator ==(Object other) =>
      other is ComposeState &&
      other.active == active &&
      identical(other.originalDraft, originalDraft) &&
      other.lat == lat &&
      other.lng == lng &&
      other.body == body &&
      other.visibility == visibility &&
      other.originalBody == originalBody &&
      other.originalVisibility == originalVisibility &&
      other.submitting == submitting &&
      other.photo?.path == photo?.path &&
      other.photoCleared == photoCleared;

  @override
  int get hashCode => Object.hash(
    active,
    identityHashCode(originalDraft),
    lat,
    lng,
    body,
    visibility,
    originalBody,
    originalVisibility,
    submitting,
    photo?.path,
    photoCleared,
  );
}

// ── Notifier ──────────────────────────────────────────────────────────────────

class ComposeNotifier extends Notifier<ComposeState> {
  @override
  ComposeState build() => const ComposeState();

  /// Activates a fresh create flow. Called by the FAB before pin placement begins.
  void beginCreate() {
    state = const ComposeState(active: true);
  }

  /// Activates an edit-draft flow. The compose form opens immediately;
  /// placement is disabled because the location is already fixed.
  void beginEdit(Post draft) {
    state = ComposeState(
      active: true,
      originalDraft: draft,
      lat: draft.lat,
      lng: draft.lng,
      body: draft.body,
      visibility: draft.visibility,
      originalBody: draft.body,
      originalVisibility: draft.visibility,
    );
  }

  /// Records the dropped coordinate. No-op when editing a draft (location locked).
  void commitPin(double lat, double lng) {
    if (!state.active || state.draftId != null) return;
    state = state.copyWith(lat: lat, lng: lng);
  }

  /// Attaches or swaps the locally captured photo. No-op when inactive or
  /// when editing a draft (photo is locked to the original).
  void setPhoto(XFile file) {
    if (!state.active || state.draftId != null) return;
    state = state.copyWith(photo: file);
  }

  /// Removes the current photo. In a fresh compose, clears the local file. In
  /// edit-draft, sets [photoCleared] so save time knows to PATCH away the image.
  /// No-op when inactive.
  void clearPhoto() {
    if (!state.active) return;
    if (state.draftId != null) {
      state = state.copyWith(photoCleared: true);
    } else {
      state = state.copyWith(clearPhoto: true);
    }
  }

  /// Writes the current form body to the provider.
  /// No-op when the surface is inactive (e.g. called from deactivate after cancel).
  void setBody(String body) {
    if (!state.active) return;
    state = state.copyWith(body: body);
  }

  /// Writes the current visibility to the provider.
  /// No-op when the surface is inactive.
  void setVisibility(Visibility visibility) {
    if (!state.active) return;
    state = state.copyWith(visibility: visibility);
  }

  /// Saves the current content as a draft, then clears the surface state.
  ///
  /// Fresh create: calls [createPost] with `publish: false`. If a photo is
  /// attached, resizes and uploads it first, passing the resulting key.
  /// Edit: diffs against [originalBody]/[originalVisibility], patches only
  /// changed fields, then updates [draftsProvider]. A photo-only clear
  /// ([photoCleared] with no body/visibility change) has no server-side
  /// effect — see its doc comment — so it triggers no API call.
  ///
  /// Throws on API error (caller shows snackbar). Clears state on success.
  Future<void> saveDraft() async {
    if (!state.active || state.submitting) return;
    state = state.copyWith(submitting: true);
    try {
      if (state.draftId == null) {
        final imageKey = await _uploadPhotoIfPresent();
        final fn = ref.read(composeCreateFnProvider);
        await fn(
          body: state.body,
          lat: state.lat!,
          lng: state.lng!,
          visibility: state.visibility,
          publish: false,
          postType: state.postType,
          imageKey: imageKey,
        );
      } else {
        final bodyChanged = state.body.trim() != state.originalBody.trim();
        final visChanged = state.visibility != state.originalVisibility;
        if (bodyChanged || visChanged) {
          final fn = ref.read(composeEditFnProvider);
          await fn(
            state.draftId!,
            body: bodyChanged ? state.body.trim() : null,
            visibility: visChanged ? state.visibility : null,
          );
          final orig = state.originalDraft!;
          final updated = orig.copyWith(
            body: bodyChanged ? state.body.trim() : orig.body,
            visibility: visChanged ? state.visibility : orig.visibility,
          );
          ref.read(draftsProvider.notifier).updateDraft(updated);
        }
      }
      state = const ComposeState();
    } catch (_) {
      state = state.copyWith(submitting: false);
      rethrow;
    }
  }

  /// Resizes and uploads [state.photo] if present; returns the object key or null.
  Future<String?> _uploadPhotoIfPresent() async {
    final photo = state.photo;
    if (photo == null) return null;
    final resize = ref.read(mediaResizeFnProvider);
    final requestUrl = ref.read(mediaUploadUrlFnProvider);
    final put = ref.read(mediaPutBytesFnProvider);
    final bytes = await resize(photo.path);
    final (:uploadUrl, :key) = await requestUrl(
      kind: 'post',
      contentType: 'image/webp',
      contentLength: bytes.length,
    );
    await put(uploadUrl, bytes, 'image/webp');
    return key;
  }

  /// Publishes the current content, then clears the surface state.
  ///
  /// Fresh create: calls [createPost] with `publish: true`.
  /// Edit: diffs, patches, then calls [publishPost] and removes from [draftsProvider].
  ///
  /// Throws on API error. Clears state on success. Returns the published post's
  /// id (so the caller can render it optimistically on the map), or null if the
  /// surface wasn't active.
  Future<String?> publish() async {
    if (!state.active || state.submitting) return null;
    state = state.copyWith(submitting: true);
    try {
      final String id;
      if (state.draftId == null) {
        final imageKey = await _uploadPhotoIfPresent();
        final fn = ref.read(composeCreateFnProvider);
        id = await fn(
          body: state.body,
          lat: state.lat!,
          lng: state.lng!,
          visibility: state.visibility,
          publish: true,
          postType: state.postType,
          imageKey: imageKey,
        );
      } else {
        final bodyChanged = state.body.trim() != state.originalBody.trim();
        final visChanged = state.visibility != state.originalVisibility;
        if (bodyChanged || visChanged) {
          final fn = ref.read(composeEditFnProvider);
          await fn(
            state.draftId!,
            body: bodyChanged ? state.body.trim() : null,
            visibility: visChanged ? state.visibility : null,
          );
        }
        final pubFn = ref.read(composePublishFnProvider);
        await pubFn(state.draftId!);
        ref.read(draftsProvider.notifier).removeDraft(state.draftId!);
        id = state.draftId!;
      }
      state = const ComposeState();
      return id;
    } catch (_) {
      state = state.copyWith(submitting: false);
      rethrow;
    }
  }

  /// Clears the surface state without making any API call.
  void cancel() {
    state = const ComposeState();
  }
}

final composeProvider = NotifierProvider<ComposeNotifier, ComposeState>(
  ComposeNotifier.new,
  name: 'compose',
);
