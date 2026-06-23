import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/posts/ui/edit_draft_panel.dart';
import 'package:geo_social/features/posts/ui/visibility_selector.dart';
import 'package:geo_social/features/profile/drafts_provider.dart';

import '../../../support/fixtures.dart';

// ── Fake DraftsApi ────────────────────────────────────────────────────────────

class _FakeDraftsApi implements DraftsApi {
  _FakeDraftsApi(this._draft);
  final Post _draft;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getDrafts() async =>
      ([_draft], <String, PostStats>{});

  @override
  Future<String> publishPost(String id) async => id;

  @override
  Future<void> deletePost(String id) async {}
}

// ── Test host ─────────────────────────────────────────────────────────────────
// Watches panelStackProvider so that pop() unmounts EditDraftPanel and stops
// any spinner animations — mirrors how map_screen hosts the panel in production.

class _PanelHost extends ConsumerWidget {
  const _PanelHost({required this.draft, this.editPost, this.publishPost});

  final Post draft;
  final Future<void> Function(String id,
      {String? body, Visibility? visibility})? editPost;
  final Future<String> Function(String id)? publishPost;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stack = ref.watch(panelStackProvider);
    if (stack.isEmpty) return const SizedBox.shrink();
    return EditDraftPanel(draft: draft, editPost: editPost, publishPost: publishPost);
  }
}

// ── Pump helper ───────────────────────────────────────────────────────────────

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required Post draft,
  Future<void> Function(String id,
          {String? body, Visibility? visibility})?
      editPost,
  Future<String> Function(String id)? publishPost,
}) async {
  final api = _FakeDraftsApi(draft);
  final container = ProviderContainer(
    overrides: [draftsApiProvider.overrideWithValue(api)],
  );
  addTearDown(container.dispose);

  // Prime draftsProvider and hold a subscription for the container's lifetime
  // so autoDispose never schedules a dangling timer during the test.
  await container.read(draftsProvider.future);
  container.listen(draftsProvider, (_, _) {});

  // Push a stack entry so pop() has something to remove and the host unmounts
  // the panel (clearing _saving / stopping any spinner animation).
  container.read(panelStackProvider.notifier).push(const DraftsEntry());

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: _PanelHost(
          draft: draft,
          editPost: editPost,
          publishPost: publishPost,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('EditDraftPanel', () {
    testWidgets('seeds body and visibility from the draft', (tester) async {
      final draft = buildPost(body: 'My draft text', visibility: Visibility.friends);
      await _pump(tester, draft: draft);

      expect(find.text('My draft text'), findsOneWidget);
      // VisibilitySelector reflects the seeded visibility.
      expect(find.text('Friends'), findsOneWidget);
    });

    testWidgets('shows the draft fixed coordinates in the location header', (tester) async {
      final draft = buildPost(lat: 51.51234, lng: -0.09876);
      await _pump(tester, draft: draft);

      expect(find.text('51.51234, -0.09876'), findsOneWidget);
    });

    testWidgets('Save draft with changed body calls editPost with only body and updates draft', (tester) async {
      final draft = buildPost(id: 'd1', body: 'Original', visibility: Visibility.public);
      String? editedId;
      String? editedBody;
      Visibility? editedVis;

      final container = await _pump(
        tester,
        draft: draft,
        editPost: (id, {body, visibility}) async {
          editedId = id;
          editedBody = body;
          editedVis = visibility;
        },
      );

      await tester.enterText(find.byType(TextField), 'Updated text');
      await tester.pump();
      await tester.tap(find.text('Save draft'));
      await tester.pumpAndSettle();

      expect(editedId, 'd1');
      expect(editedBody, 'Updated text');
      expect(editedVis, isNull); // visibility unchanged — must not be sent
      final posts = container.read(draftsProvider).value!;
      expect(posts.first.body, 'Updated text');
    });

    testWidgets('Save draft with changed visibility calls editPost with only visibility', (tester) async {
      final draft = buildPost(id: 'd1', body: 'Hello', visibility: Visibility.public);
      Visibility? editedVis;
      String? editedBody;

      await _pump(
        tester,
        draft: draft,
        editPost: (id, {body, visibility}) async {
          editedBody = body;
          editedVis = visibility;
        },
      );

      // Tap VisibilitySelector to cycle to Friends.
      await tester.tap(find.byType(VisibilitySelector));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save draft'));
      await tester.pumpAndSettle();

      expect(editedBody, isNull);
      expect(editedVis, isNotNull);
    });

    testWidgets('Save draft with no changes skips editPost and pops panel', (tester) async {
      final draft = buildPost(body: 'Hello');
      var editPostCalled = false;

      final container = await _pump(
        tester,
        draft: draft,
        editPost: (id, {body, visibility}) async => editPostCalled = true,
      );

      await tester.tap(find.text('Save draft'));
      await tester.pumpAndSettle();

      expect(editPostCalled, isFalse);
      expect(container.read(panelStackProvider), isEmpty);
    });

    testWidgets('Save draft pops the panel on success', (tester) async {
      final draft = buildPost(body: 'Hello');
      final container = await _pump(tester, draft: draft);

      await tester.tap(find.text('Save draft'));
      await tester.pumpAndSettle();

      expect(container.read(panelStackProvider), isEmpty);
    });

    testWidgets('Publish calls editPost (if changed), publishPost and removes draft from stack', (tester) async {
      final draft = buildPost(id: 'd1', body: 'Original');
      String? publishedId;
      String? editedBody;

      final container = await _pump(
        tester,
        draft: draft,
        editPost: (id, {body, visibility}) async => editedBody = body,
        publishPost: (id) async {
          publishedId = id;
          return id;
        },
      );

      await tester.enterText(find.byType(TextField), 'Edited before publish');
      await tester.pump();
      await tester.tap(find.widgetWithText(ElevatedButton, 'Publish'));
      await tester.pumpAndSettle();

      expect(editedBody, 'Edited before publish');
      expect(publishedId, 'd1');
      // Draft removed from provider list.
      expect(container.read(draftsProvider).value, isEmpty);
      // Panel popped.
      expect(container.read(panelStackProvider), isEmpty);
    });

    testWidgets('Discard pops the panel without API calls', (tester) async {
      final draft = buildPost(body: 'Hello');
      var editPostCalled = false;

      final container = await _pump(
        tester,
        draft: draft,
        editPost: (id, {body, visibility}) async => editPostCalled = true,
      );

      // No body change → close button dismisses immediately.
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(editPostCalled, isFalse);
      expect(container.read(panelStackProvider), isEmpty);
    });

    testWidgets('Discard with unsaved changes shows confirm dialog', (tester) async {
      final draft = buildPost(body: 'Hello');
      final container = await _pump(tester, draft: draft);

      await tester.enterText(find.byType(TextField), 'Hello changed');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      // Stack not yet popped.
      expect(container.read(panelStackProvider), isNotEmpty);

      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      expect(container.read(panelStackProvider), isEmpty);
    });
  });
}
