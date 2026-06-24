import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/profile/drafts_provider.dart';
import 'posts_api.dart' as posts_api;

// ── API seams ─────────────────────────────────────────────────────────────────
// Providers that inject the real API calls so tests can substitute fakes via
// ProviderContainer overrides without touching widget constructors.

typedef CreatePostFn = Future<String> Function({
  required String body,
  required double lat,
  required double lng,
  required Visibility visibility,
  required bool publish,
});

typedef EditPostFn = Future<void> Function(
  String id, {
  String? body,
  Visibility? visibility,
});

typedef PublishPostFn = Future<String> Function(String id);

final createPostFnProvider = Provider<CreatePostFn>(
  (ref) => ({required body, required lat, required lng, required visibility, required publish}) =>
      posts_api.createPost(
          body: body, lat: lat, lng: lng, visibility: visibility, publish: publish),
  name: 'createPostFn',
);

final editPostFnProvider = Provider<EditPostFn>(
  (ref) => posts_api.editPost,
  name: 'editPostFn',
);

final publishPostFnProvider = Provider<PublishPostFn>(
  (ref) => posts_api.publishPost,
  name: 'publishPostFn',
);

// ── State ─────────────────────────────────────────────────────────────────────

/// Settled state of the create-post / edit-draft surface for its whole
/// lifetime, cleared on submit or cancel.
///
/// Survives navigating between pin placement and the compose form: body and
/// visibility typed into the form are preserved when the user pops back to
/// adjust the pin.
class CreatePostState {
  const CreatePostState({
    this.active = false,
    this.originalDraft,
    this.lat,
    this.lng,
    this.body = '',
    this.visibility = Visibility.public,
    this.originalBody = '',
    this.originalVisibility = Visibility.public,
    this.submitting = false,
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

  /// Non-null only while editing a draft.
  String? get draftId => originalDraft?.id;

  CreatePostState copyWith({
    bool? active,
    Post? originalDraft,
    double? lat,
    double? lng,
    String? body,
    Visibility? visibility,
    String? originalBody,
    Visibility? originalVisibility,
    bool? submitting,
  }) =>
      CreatePostState(
        active: active ?? this.active,
        originalDraft: originalDraft ?? this.originalDraft,
        lat: lat ?? this.lat,
        lng: lng ?? this.lng,
        body: body ?? this.body,
        visibility: visibility ?? this.visibility,
        originalBody: originalBody ?? this.originalBody,
        originalVisibility: originalVisibility ?? this.originalVisibility,
        submitting: submitting ?? this.submitting,
      );

  @override
  bool operator ==(Object other) =>
      other is CreatePostState &&
      other.active == active &&
      identical(other.originalDraft, originalDraft) &&
      other.lat == lat &&
      other.lng == lng &&
      other.body == body &&
      other.visibility == visibility &&
      other.originalBody == originalBody &&
      other.originalVisibility == originalVisibility &&
      other.submitting == submitting;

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
      );
}

// ── Notifier ──────────────────────────────────────────────────────────────────

class CreatePostNotifier extends Notifier<CreatePostState> {
  @override
  CreatePostState build() => const CreatePostState();

  /// Activates a fresh create flow. Called by the FAB before pin placement begins.
  void beginCreate() {
    state = const CreatePostState(active: true);
  }

  /// Activates an edit-draft flow. The compose form opens immediately;
  /// placement is disabled because the location is already fixed.
  void beginEdit(Post draft) {
    state = CreatePostState(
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
  /// Fresh create: calls [createPost] with `publish: false`.
  /// Edit: diffs against [originalBody]/[originalVisibility], patches only
  /// changed fields, then updates [draftsProvider] with the new values.
  ///
  /// Throws on API error (caller shows snackbar). Clears state on success.
  Future<void> saveDraft() async {
    if (!state.active || state.submitting) return;
    state = state.copyWith(submitting: true);
    try {
      if (state.draftId == null) {
        final fn = ref.read(createPostFnProvider);
        await fn(
          body: state.body,
          lat: state.lat!,
          lng: state.lng!,
          visibility: state.visibility,
          publish: false,
        );
      } else {
        final bodyChanged = state.body.trim() != state.originalBody.trim();
        final visChanged = state.visibility != state.originalVisibility;
        if (bodyChanged || visChanged) {
          final fn = ref.read(editPostFnProvider);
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
      state = const CreatePostState();
    } catch (_) {
      state = state.copyWith(submitting: false);
      rethrow;
    }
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
        final fn = ref.read(createPostFnProvider);
        id = await fn(
          body: state.body,
          lat: state.lat!,
          lng: state.lng!,
          visibility: state.visibility,
          publish: true,
        );
      } else {
        final bodyChanged = state.body.trim() != state.originalBody.trim();
        final visChanged = state.visibility != state.originalVisibility;
        if (bodyChanged || visChanged) {
          final fn = ref.read(editPostFnProvider);
          await fn(
            state.draftId!,
            body: bodyChanged ? state.body.trim() : null,
            visibility: visChanged ? state.visibility : null,
          );
        }
        final pubFn = ref.read(publishPostFnProvider);
        await pubFn(state.draftId!);
        ref.read(draftsProvider.notifier).removeDraft(state.draftId!);
        id = state.draftId!;
      }
      state = const CreatePostState();
      return id;
    } catch (_) {
      state = state.copyWith(submitting: false);
      rethrow;
    }
  }

  /// Clears the surface state without making any API call.
  void cancel() {
    state = const CreatePostState();
  }
}

final createPostProvider =
    NotifierProvider<CreatePostNotifier, CreatePostState>(
  CreatePostNotifier.new,
  name: 'createPost',
);
