import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/profile/drafts_provider.dart';
import 'package:geo_social/features/profile/ui/drafts_screen.dart';

import '../../../support/fixtures.dart';

// ── Fake API ──────────────────────────────────────────────────────────────────

class _FakeDraftsApi implements DraftsApi {
  _FakeDraftsApi({List<Post>? drafts}) : _drafts = drafts ?? [];

  final List<Post> _drafts;
  String? lastPublishedId;
  String? lastDeletedId;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getDrafts() async =>
      (_drafts, <String, PostStats>{});

  @override
  Future<String> publishPost(String id) async {
    lastPublishedId = id;
    return id;
  }

  @override
  Future<void> deletePost(String id) async {
    lastDeletedId = id;
  }
}

// ── Pump helper ───────────────────────────────────────────────────────────────

Future<ProviderContainer> _pump(WidgetTester tester, _FakeDraftsApi api) async {
  final container = ProviderContainer(
    overrides: [draftsApiProvider.overrideWithValue(api)],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: DraftsScreen())),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('DraftsScreen', () {
    testWidgets('shows empty state when there are no drafts', (tester) async {
      await _pump(tester, _FakeDraftsApi());
      expect(find.text('No drafts'), findsOneWidget);
    });

    testWidgets('renders each draft body', (tester) async {
      final drafts = [
        buildPost(id: 'd1', body: 'First draft'),
        buildPost(id: 'd2', body: 'Second draft'),
      ];
      await _pump(tester, _FakeDraftsApi(drafts: drafts));

      expect(find.text('First draft'), findsOneWidget);
      expect(find.text('Second draft'), findsOneWidget);
    });

    testWidgets('publish button calls api and removes draft from list', (
      tester,
    ) async {
      final api = _FakeDraftsApi(
        drafts: [
          buildPost(id: 'd1', body: 'Draft one'),
          buildPost(id: 'd2', body: 'Draft two'),
        ],
      );
      await _pump(tester, api);

      await tester.tap(find.text('Publish').first);
      await tester.pumpAndSettle();

      expect(api.lastPublishedId, 'd1');
      expect(find.text('Draft one'), findsNothing);
      expect(find.text('Draft two'), findsOneWidget);
    });

    testWidgets('delete button calls api and removes draft from list', (
      tester,
    ) async {
      final api = _FakeDraftsApi(
        drafts: [
          buildPost(id: 'd1', body: 'Draft one'),
          buildPost(id: 'd2', body: 'Draft two'),
        ],
      );
      await _pump(tester, api);

      await tester.tap(find.text('Delete').first);
      await tester.pumpAndSettle();

      expect(api.lastDeletedId, 'd1');
      expect(find.text('Draft one'), findsNothing);
      expect(find.text('Draft two'), findsOneWidget);
    });

    testWidgets('edit button pushes CreatePostEntry with the draft post', (
      tester,
    ) async {
      final draft = buildPost(id: 'd1', body: 'My draft');
      final container = await _pump(tester, _FakeDraftsApi(drafts: [draft]));

      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      final stack = container.read(panelStackProvider);
      expect(stack, hasLength(1));
      expect(stack.first, isA<CreatePostEntry>());
      expect((stack.first as CreatePostEntry).draft, draft);
    });
  });
}
