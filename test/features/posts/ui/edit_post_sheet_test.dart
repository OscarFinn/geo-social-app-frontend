import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/visibility.dart' as post_visibility;
import 'package:geo_social/features/posts/ui/edit_post_sheet.dart';

import '../../../support/fixtures.dart';

Future<void> _pump(WidgetTester tester, Widget sheet) async {
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: sheet)));
}

void main() {
  group('EditPostSheet', () {
    group('for a draft (publishedAt == null)', () {
      testWidgets('body field is shown prefilled with post body', (
        tester,
      ) async {
        final post = buildPost(
          id: '1',
          body: 'original body',
          publishedAt: null,
        );
        await _pump(tester, EditPostSheet(post: post, onEdited: (_) {}));

        expect(find.byKey(const Key('edit-body-field')), findsOneWidget);
        final tf = tester.widget<TextField>(
          find.byKey(const Key('edit-body-field')),
        );
        expect(tf.controller?.text, 'original body');
      });

      testWidgets('visibility selector is shown with initial value', (
        tester,
      ) async {
        final post = buildPost(
          id: '1',
          visibility: post_visibility.Visibility.friends,
          publishedAt: null,
        );
        await _pump(tester, EditPostSheet(post: post, onEdited: (_) {}));

        expect(find.byKey(const Key('visibility-selector')), findsOneWidget);
        expect(
          tester
              .widget<SegmentedButton<post_visibility.Visibility>>(
                find.byKey(const Key('visibility-selector')),
              )
              .selected,
          {post_visibility.Visibility.friends},
        );
      });

      testWidgets(
        'saving with changed body and visibility calls editPost with both',
        (tester) async {
          String? capturedId;
          String? capturedBody;
          post_visibility.Visibility? capturedVisibility;

          final post = buildPost(
            id: '1',
            body: 'original',
            visibility: post_visibility.Visibility.public,
            publishedAt: null,
          );

          await _pump(
            tester,
            EditPostSheet(
              post: post,
              onEdited: (_) {},
              editPost: (id, {body, visibility}) async {
                capturedId = id;
                capturedBody = body;
                capturedVisibility = visibility;
              },
            ),
          );

          await tester.enterText(
            find.byKey(const Key('edit-body-field')),
            'updated body',
          );
          await tester.tap(find.text('Private'));
          await tester.pump();
          await tester.tap(find.byKey(const Key('edit-save-button')));
          await tester.pumpAndSettle();

          expect(capturedId, '1');
          expect(capturedBody, 'updated body');
          expect(capturedVisibility, post_visibility.Visibility.private);
        },
      );

      testWidgets('onEdited is called with updated post after save', (
        tester,
      ) async {
        post_visibility.Visibility? editedVisibility;
        String? editedBody;

        final post = buildPost(
          id: '1',
          body: 'original',
          visibility: post_visibility.Visibility.public,
          publishedAt: null,
        );

        await _pump(
          tester,
          EditPostSheet(
            post: post,
            onEdited: (p) {
              editedVisibility = p.visibility;
              editedBody = p.body;
            },
            editPost: (_, {body, visibility}) async {},
          ),
        );

        await tester.enterText(
          find.byKey(const Key('edit-body-field')),
          'new body',
        );
        await tester.tap(find.text('Private'));
        await tester.pump();
        await tester.tap(find.byKey(const Key('edit-save-button')));
        await tester.pumpAndSettle();

        expect(editedBody, 'new body');
        expect(editedVisibility, post_visibility.Visibility.private);
      });

      testWidgets('saving without changes does not call editPost', (
        tester,
      ) async {
        var editCalled = false;
        final post = buildPost(
          id: '1',
          body: 'original',
          visibility: post_visibility.Visibility.public,
          publishedAt: null,
        );

        await _pump(
          tester,
          EditPostSheet(
            post: post,
            onEdited: (_) {},
            editPost: (_, {body, visibility}) async {
              editCalled = true;
            },
          ),
        );

        await tester.tap(find.byKey(const Key('edit-save-button')));
        await tester.pumpAndSettle();

        expect(editCalled, false);
      });
    });

    group('for a published post (publishedAt != null)', () {
      testWidgets('body field is not shown', (tester) async {
        final post = buildPost(id: '1', publishedAt: DateTime(2026, 5, 1));
        await _pump(tester, EditPostSheet(post: post, onEdited: (_) {}));

        expect(find.byKey(const Key('edit-body-field')), findsNothing);
      });

      testWidgets('visibility selector is shown', (tester) async {
        final post = buildPost(id: '1', publishedAt: DateTime(2026, 5, 1));
        await _pump(tester, EditPostSheet(post: post, onEdited: (_) {}));

        expect(find.byKey(const Key('visibility-selector')), findsOneWidget);
      });

      testWidgets('saving calls editPost with visibility only (no body)', (
        tester,
      ) async {
        String? capturedId;
        bool bodySent = false;
        post_visibility.Visibility? capturedVisibility;

        final post = buildPost(
          id: '1',
          visibility: post_visibility.Visibility.public,
          publishedAt: DateTime(2026, 5, 1),
        );

        await _pump(
          tester,
          EditPostSheet(
            post: post,
            onEdited: (_) {},
            editPost: (id, {body, visibility}) async {
              capturedId = id;
              bodySent = body != null;
              capturedVisibility = visibility;
            },
          ),
        );

        await tester.tap(find.text('Private'));
        await tester.pump();
        await tester.tap(find.byKey(const Key('edit-save-button')));
        await tester.pumpAndSettle();

        expect(capturedId, '1');
        expect(bodySent, false);
        expect(capturedVisibility, post_visibility.Visibility.private);
      });
    });
  });
}
