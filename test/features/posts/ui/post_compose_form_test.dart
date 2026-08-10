import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/posts/ui/post_compose_form.dart';
import 'package:geo_social/features/posts/ui/visibility_selector.dart';

const _mediaKey = Key('test-media-slot');

Future<void> _pump(
  WidgetTester tester, {
  // Phone-height surface: the default 800x600 is shorter than the form, so
  // controls near the bottom fall outside the viewport and taps miss them.
  Size surface = const Size(400, 900),
  String initialBody = '',
  Visibility initialVisibility = Visibility.public,
  void Function(String body, Visibility visibility)? onSaveDraft,
  void Function(String body, Visibility visibility)? onPublish,
  VoidCallback? onDiscard,
  bool isSubmitting = false,
  Future<void> Function()? onCapturePhoto,
  bool hasPhoto = false,
  VoidCallback? onRemovePhoto,
  ScrollController? scrollController,
  Widget media = const SizedBox(key: _mediaKey, height: 80),
  double keyboardInset = 0,
}) {
  tester.view
    ..physicalSize = surface
    ..devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  return tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(viewInsets: EdgeInsets.only(bottom: keyboardInset)),
            child: Scaffold(
              body: PostComposeForm(
                media: media,
                scrollController: scrollController,
                initialBody: initialBody,
                initialVisibility: initialVisibility,
                onSaveDraft: onSaveDraft ?? (_, _) {},
                onPublish: onPublish ?? (_, _) {},
                onDiscard: onDiscard ?? () {},
                isSubmitting: isSubmitting,
                onCapturePhoto: onCapturePhoto,
                hasPhoto: hasPhoto,
                onRemovePhoto: onRemovePhoto,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('PostComposeForm', () {
    testWidgets('renders the media slot', (tester) async {
      await _pump(tester);
      expect(find.byKey(_mediaKey), findsOneWidget);
    });

    testWidgets(
      'renders body field, visibility selector, Save draft and Publish',
      (tester) async {
        await _pump(tester);
        expect(find.byType(TextField), findsOneWidget);
        expect(find.byType(VisibilitySelector), findsOneWidget);
        expect(find.text('Save draft'), findsOneWidget);
        expect(find.text('Publish'), findsOneWidget);
      },
    );

    testWidgets('seeds initial body in the text field', (tester) async {
      await _pump(tester, initialBody: 'Existing text');
      expect(find.text('Existing text'), findsOneWidget);
    });

    testWidgets('seeds initial visibility in the selector', (tester) async {
      await _pump(tester, initialVisibility: Visibility.friends);
      final selector = tester.widget<VisibilitySelector>(
        find.byType(VisibilitySelector),
      );
      expect(selector.value, Visibility.friends);
    });

    testWidgets('Publish is disabled when body is empty', (tester) async {
      await _pump(tester);
      final button = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Publish'),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets(
      'Publish is enabled when body is non-empty and fires onPublish',
      (tester) async {
        String? capturedBody;
        Visibility? capturedVis;
        await _pump(
          tester,
          onPublish: (body, vis) {
            capturedBody = body;
            capturedVis = vis;
          },
        );
        await tester.enterText(find.byType(TextField), 'Hello world');
        await tester.pump();
        await tester.tap(find.widgetWithText(ElevatedButton, 'Publish'));
        expect(capturedBody, 'Hello world');
        expect(capturedVis, Visibility.public);
      },
    );

    testWidgets('Save draft is always enabled and fires onSaveDraft', (
      tester,
    ) async {
      String? capturedBody;
      Visibility? capturedVis;
      await _pump(
        tester,
        onSaveDraft: (body, vis) {
          capturedBody = body;
          capturedVis = vis;
        },
      );
      await tester.tap(find.text('Save draft'));
      expect(capturedBody, '');
      expect(capturedVis, Visibility.public);
    });

    testWidgets('while isSubmitting both buttons are disabled', (tester) async {
      await _pump(tester, isSubmitting: true);
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pump();

      final draftBtn = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Save draft'),
      );
      final publishBtn = tester
          .widgetList<ElevatedButton>(find.byType(ElevatedButton))
          .first;
      expect(draftBtn.onPressed, isNull);
      expect(publishBtn.onPressed, isNull);
    });

    testWidgets('while isSubmitting Publish shows a spinner', (tester) async {
      await _pump(tester, isSubmitting: true);
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pump();

      expect(find.text('Publish'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    // ── Discard guard ──────────────────────────────────────────────────────────

    testWidgets('close with no changes calls onDiscard directly', (
      tester,
    ) async {
      var discarded = false;
      await _pump(tester, onDiscard: () => discarded = true);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(discarded, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('close after body change shows confirm dialog', (tester) async {
      var discarded = false;
      await _pump(tester, onDiscard: () => discarded = true);

      await tester.enterText(find.byType(TextField), 'Something');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(discarded, isFalse);
      expect(find.byType(AlertDialog), findsOneWidget);
    });

    testWidgets('close after visibility change shows confirm dialog', (
      tester,
    ) async {
      var discarded = false;
      await _pump(tester, onDiscard: () => discarded = true);

      // Change visibility via VisibilitySelector — tap the widget to cycle.
      final selector = find.byType(VisibilitySelector);
      await tester.tap(selector);
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(discarded, isFalse);
      expect(find.byType(AlertDialog), findsOneWidget);
    });

    testWidgets('confirming discard calls onDiscard', (tester) async {
      var discarded = false;
      await _pump(tester, onDiscard: () => discarded = true);

      await tester.enterText(find.byType(TextField), 'Something');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      expect(discarded, isTrue);
    });

    testWidgets(
      'cancelling discard keeps dialog closed without calling onDiscard',
      (tester) async {
        var discarded = false;
        await _pump(tester, onDiscard: () => discarded = true);

        await tester.enterText(find.byType(TextField), 'Something');
        await tester.pump();
        await tester.tap(find.byIcon(Icons.close));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(discarded, isFalse);
        expect(find.byType(AlertDialog), findsNothing);
      },
    );

    testWidgets('close with body matching initialBody calls onDiscard directly', (
      tester,
    ) async {
      var discarded = false;
      await _pump(
        tester,
        initialBody: 'Hello',
        onDiscard: () => discarded = true,
      );

      // The body already matches initialBody — no change — should close directly.
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(discarded, isTrue);
    });

    // ── Photo controls ─────────────────────────────────────────────────────────

    testWidgets(
      'shows Add photo button when onCapturePhoto provided and hasPhoto is false',
      (tester) async {
        await _pump(tester, onCapturePhoto: () async {});
        expect(find.text('Add photo'), findsOneWidget);
        expect(find.text('Retake'), findsNothing);
        expect(find.text('Remove photo'), findsNothing);
      },
    );

    testWidgets(
      'shows Retake and Remove photo buttons when onCapturePhoto provided and hasPhoto is true',
      (tester) async {
        await _pump(
          tester,
          onCapturePhoto: () async {},
          hasPhoto: true,
          onRemovePhoto: () {},
        );
        expect(find.text('Retake'), findsOneWidget);
        expect(find.text('Remove photo'), findsOneWidget);
        expect(find.text('Add photo'), findsNothing);
      },
    );

    testWidgets(
      'shows only Remove photo when onCapturePhoto is null and onRemovePhoto provided',
      (tester) async {
        await _pump(tester, onRemovePhoto: () {});
        expect(find.text('Remove photo'), findsOneWidget);
        expect(find.text('Add photo'), findsNothing);
        expect(find.text('Retake'), findsNothing);
      },
    );

    testWidgets(
      'no photo controls shown when both onCapturePhoto and onRemovePhoto are null',
      (tester) async {
        await _pump(tester);
        expect(find.text('Add photo'), findsNothing);
        expect(find.text('Retake'), findsNothing);
        expect(find.text('Remove photo'), findsNothing);
      },
    );

    testWidgets('tapping Add photo calls onCapturePhoto', (tester) async {
      var called = false;
      await _pump(
        tester,
        onCapturePhoto: () async {
          called = true;
        },
      );
      await tester.tap(find.text('Add photo'));
      await tester.pump();
      expect(called, isTrue);
    });

    testWidgets('tapping Retake calls onCapturePhoto', (tester) async {
      var called = false;
      await _pump(
        tester,
        onCapturePhoto: () async {
          called = true;
        },
        hasPhoto: true,
        onRemovePhoto: () {},
      );
      await tester.tap(find.text('Retake'));
      await tester.pump();
      expect(called, isTrue);
    });

    testWidgets('tapping Remove photo calls onRemovePhoto', (tester) async {
      var called = false;
      await _pump(
        tester,
        onCapturePhoto: () async {},
        hasPhoto: true,
        onRemovePhoto: () {
          called = true;
        },
      );
      await tester.tap(find.text('Remove photo'));
      await tester.pump();
      expect(called, isTrue);
    });

    testWidgets(
      'attaching a photo (hasPhoto flips to true) triggers discard dialog on close',
      (tester) async {
        var discarded = false;
        // initialHasPhoto defaults to false; hasPhoto: true simulates a photo
        // being captured after the form opened — the baseline differs, so the
        // discard guard must fire.
        await _pump(
          tester,
          onCapturePhoto: () async {},
          hasPhoto: true,
          onRemovePhoto: () {},
          onDiscard: () => discarded = true,
        );
        await tester.tap(find.byIcon(Icons.close));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(discarded, isFalse);
      },
    );

    // ── Keystroke cost ─────────────────────────────────────────────────────────

    testWidgets('typing does not rebuild the form', (tester) async {
      await _pump(tester);
      // Focus first: gaining focus legitimately rebuilds (it reveals Done), so
      // measuring from an unfocused field would attribute that to the keystroke.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      // A rebuild reconstructs every child widget, so a surviving instance
      // identity proves the keystroke never reached the form's build.
      final before = tester.widget<VisibilitySelector>(
        find.byType(VisibilitySelector),
      );

      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pump();

      final after = tester.widget<VisibilitySelector>(
        find.byType(VisibilitySelector),
      );
      expect(identical(before, after), isTrue);
    });

    testWidgets('Publish still tracks the body as it is typed and cleared', (
      tester,
    ) async {
      await _pump(tester);
      ElevatedButton publish() => tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Publish'),
      );
      expect(publish().onPressed, isNull);

      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pump();
      expect(publish().onPressed, isNotNull);

      await tester.enterText(find.byType(TextField), '   ');
      await tester.pump();
      expect(publish().onPressed, isNull);
    });

    // ── Keyboard dismissal ─────────────────────────────────────────────────────

    bool bodyHasFocus(WidgetTester tester) => tester
        .widget<EditableText>(find.byType(EditableText))
        .focusNode
        .hasFocus;

    testWidgets('the return key stays a newline, not a submit action', (
      tester,
    ) async {
      await _pump(tester);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.textInputAction, isNot(TextInputAction.done));
    });

    testWidgets('Done sits below the input, focused or not', (tester) async {
      await _pump(tester);
      expect(find.text('Done'), findsOneWidget);

      final field = tester.getRect(find.byType(TextField));
      expect(tester.getRect(find.text('Done')).top, greaterThan(field.top));
    });

    testWidgets('tapping Done dismisses the keyboard', (tester) async {
      await _pump(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(bodyHasFocus(tester), isTrue);

      await tester.tap(find.text('Done'));
      await tester.pump();

      expect(bodyHasFocus(tester), isFalse);
    });

    testWidgets('tapping blank space dismisses the keyboard', (tester) async {
      await _pump(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(bodyHasFocus(tester), isTrue);

      await tester.tap(find.byKey(_mediaKey));
      await tester.pump();

      expect(bodyHasFocus(tester), isFalse);
    });

    testWidgets('a blank-space tap does not reach the photo controls', (
      tester,
    ) async {
      var removed = false;
      await _pump(
        tester,
        onCapturePhoto: () async {},
        hasPhoto: true,
        onRemovePhoto: () => removed = true,
      );
      await tester.tap(find.byType(TextField));
      await tester.pump();

      await tester.tap(find.byKey(_mediaKey));
      await tester.pump();

      expect(removed, isFalse);
    });
  });
}
