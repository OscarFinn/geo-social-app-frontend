import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/posts/ui/compose_visibility_control.dart';
import 'package:geo_social/features/posts/ui/post_compose_form.dart';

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
  VoidCallback? onAdjustPin,
  void Function(String body)? onBodyChanged,
  bool isSubmitting = false,
  Future<void> Function()? onCapturePhoto,
  bool hasPhoto = false,
  VoidCallback? onRemovePhoto,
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
                initialBody: initialBody,
                initialVisibility: initialVisibility,
                onSaveDraft: onSaveDraft ?? (_, _) {},
                onPublish: onPublish ?? (_, _) {},
                onDiscard: onDiscard ?? () {},
                onAdjustPin: onAdjustPin,
                onBodyChanged: onBodyChanged,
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
    testWidgets('renders the media slot only when hasPhoto is true', (
      tester,
    ) async {
      await _pump(tester, hasPhoto: true);
      expect(find.byKey(_mediaKey), findsOneWidget);
    });

    testWidgets('does not render the media slot when hasPhoto is false', (
      tester,
    ) async {
      await _pump(tester, hasPhoto: false);
      expect(find.byKey(_mediaKey), findsNothing);
    });

    testWidgets(
      'renders the caption box, visibility control, Save draft and Publish',
      (tester) async {
        await _pump(tester);
        expect(find.byKey(const Key('compose-caption-box')), findsOneWidget);
        expect(find.byType(ComposeVisibilityControl), findsOneWidget);
        expect(find.text('Save draft'), findsOneWidget);
        expect(find.text('Publish'), findsOneWidget);
      },
    );

    testWidgets('seeds initial body in the collapsed caption', (tester) async {
      await _pump(tester, initialBody: 'Existing text');
      expect(find.text('Existing text'), findsOneWidget);
    });

    testWidgets('seeds initial visibility in the control', (tester) async {
      await _pump(tester, initialVisibility: Visibility.friends);
      final control = tester.widget<ComposeVisibilityControl>(
        find.byType(ComposeVisibilityControl),
      );
      expect(control.value, Visibility.friends);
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
        await tester.tap(find.byKey(const Key('compose-caption-box')));
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'Hello world');
        await tester.pump();
        await tester.tap(find.text('Done'));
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
      await _pump(tester, isSubmitting: true, initialBody: 'Hello');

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
      await _pump(tester, isSubmitting: true, initialBody: 'Hello');

      expect(find.text('Publish'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    // ── Chrome: close / back ────────────────────────────────────────────────

    testWidgets('shows no back control by default', (tester) async {
      await _pump(tester);
      expect(find.byKey(const Key('panel-chrome-back')), findsNothing);
    });

    // Back and close are the shared scaffold's, derived from stack depth —
    // the form no longer builds either, so there is nothing here to wire.

    // ── Discard guard ────────────────────────────────────────────────────────

    testWidgets('close with no changes calls onDiscard directly', (
      tester,
    ) async {
      var discarded = false;
      await _pump(tester, onDiscard: () => discarded = true);

      await tester.tap(find.byKey(const Key('panel-chrome-close')));
      await tester.pumpAndSettle();

      expect(discarded, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('close after body change shows confirm dialog', (tester) async {
      var discarded = false;
      await _pump(tester, onDiscard: () => discarded = true);

      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Something');
      await tester.pump();
      // Editing covers the panel's chrome, so Done comes first.
      await tester.tap(find.byKey(const Key('compose-caption-done')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('panel-chrome-close')));
      await tester.pumpAndSettle();

      expect(discarded, isFalse);
      expect(find.byType(AlertDialog), findsOneWidget);
    });

    testWidgets('confirming discard calls onDiscard', (tester) async {
      var discarded = false;
      await _pump(tester, onDiscard: () => discarded = true);

      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Something');
      await tester.pump();
      // Editing covers the panel's chrome, so Done comes first.
      await tester.tap(find.byKey(const Key('compose-caption-done')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('panel-chrome-close')));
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

        await tester.tap(find.byKey(const Key('compose-caption-box')));
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'Something');
        await tester.pump();
        // Editing covers the panel's chrome, so Done comes first.
        await tester.tap(find.byKey(const Key('compose-caption-done')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('panel-chrome-close')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(discarded, isFalse);
        expect(find.byType(AlertDialog), findsNothing);
      },
    );

    testWidgets(
      'close with body matching initialBody calls onDiscard directly',
      (tester) async {
        var discarded = false;
        await _pump(
          tester,
          initialBody: 'Hello',
          onDiscard: () => discarded = true,
        );

        await tester.tap(find.byKey(const Key('panel-chrome-close')));
        await tester.pumpAndSettle();

        expect(discarded, isTrue);
      },
    );

    testWidgets(
      'attaching a photo (hasPhoto flips to true) triggers discard dialog on '
      'close',
      (tester) async {
        var discarded = false;
        await _pump(
          tester,
          onCapturePhoto: () async {},
          hasPhoto: true,
          onRemovePhoto: () {},
          onDiscard: () => discarded = true,
        );
        await tester.tap(find.byKey(const Key('panel-chrome-close')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(discarded, isFalse);
      },
    );

    // ── Controls row ─────────────────────────────────────────────────────────

    testWidgets('camera control only shown when onCapturePhoto is set', (
      tester,
    ) async {
      await _pump(tester, onCapturePhoto: () async {});
      expect(find.byKey(const Key('compose-camera-button')), findsOneWidget);
    });

    testWidgets('camera control hidden on edit-draft (onCapturePhoto null)', (
      tester,
    ) async {
      await _pump(tester);
      expect(find.byKey(const Key('compose-camera-button')), findsNothing);
    });

    testWidgets('tapping the camera control calls onCapturePhoto', (
      tester,
    ) async {
      var called = false;
      await _pump(
        tester,
        onCapturePhoto: () async {
          called = true;
        },
      );
      await tester.tap(find.byKey(const Key('compose-camera-button')));
      await tester.pump();
      expect(called, isTrue);
    });

    testWidgets('adjust-pin control only shown when onAdjustPin is set', (
      tester,
    ) async {
      await _pump(tester, onAdjustPin: () {});
      expect(
        find.byKey(const Key('compose-adjust-pin-button')),
        findsOneWidget,
      );
    });

    testWidgets('adjust-pin control hidden for edit-draft', (tester) async {
      await _pump(tester);
      expect(find.byKey(const Key('compose-adjust-pin-button')), findsNothing);
    });

    testWidgets('tapping adjust-pin flushes body/visibility then calls it', (
      tester,
    ) async {
      var adjusted = false;
      await _pump(
        tester,
        initialBody: 'Hi',
        onAdjustPin: () => adjusted = true,
      );
      await tester.tap(find.byKey(const Key('compose-adjust-pin-button')));
      await tester.pump();
      expect(adjusted, isTrue);
    });

    testWidgets('a photo shows a remove control overlaid on the photo', (
      tester,
    ) async {
      var removed = false;
      await _pump(tester, hasPhoto: true, onRemovePhoto: () => removed = true);
      expect(
        find.byKey(const Key('compose-remove-photo-button')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('compose-remove-photo-button')));
      expect(removed, isTrue);
    });

    testWidgets('no remove control when onRemovePhoto is null', (tester) async {
      await _pump(tester, hasPhoto: true);
      expect(
        find.byKey(const Key('compose-remove-photo-button')),
        findsNothing,
      );
    });

    // ── Caption: idle empty ─────────────────────────────────────────────────

    testWidgets('idle empty caption shows a hint and no expand control', (
      tester,
    ) async {
      await _pump(tester);
      expect(find.text("What's happening here?"), findsOneWidget);
      expect(find.byKey(const Key('compose-caption-expand')), findsNothing);
    });

    testWidgets('tapping the empty caption box enters editing', (tester) async {
      await _pump(tester);
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
    });

    // ── Caption: idle with text ─────────────────────────────────────────────

    testWidgets('short text has no expand control', (tester) async {
      await _pump(tester, initialBody: 'short caption');
      expect(find.byKey(const Key('compose-caption-expand')), findsNothing);
    });

    // A photo takes most of the panel, leaving the caption a short box — the
    // case where text genuinely doesn't fit and expand earns its place. With
    // no photo the caption fills the panel and the same text fits, which is
    // what the preceding test pins.
    testWidgets(
      'text too long for its box shows expand and displays from the first line',
      (tester) async {
        final body = List.generate(20, (i) => 'line $i').join('\n');
        await _pump(tester, initialBody: body, hasPhoto: true);

        expect(find.byKey(const Key('compose-caption-expand')), findsOneWidget);
        final text = tester.widget<Text>(
          find.byKey(const Key('compose-caption-text')),
        );
        expect(text.data, startsWith('line 0'));
      },
    );

    // Expanding grows the box itself rather than scrolling inside a fixed
    // one, so its height is what actually changes.
    double captionBoxHeight(WidgetTester tester) =>
        tester.getSize(find.byKey(const Key('compose-caption-box'))).height;

    testWidgets('expanding grows the box enough to hold the whole text', (
      tester,
    ) async {
      final body = List.generate(20, (i) => 'line $i').join('\n');
      await _pump(tester, initialBody: body, hasPhoto: true);
      final collapsed = captionBoxHeight(tester);

      await tester.tap(find.byKey(const Key('compose-caption-expand')));
      await tester.pump();

      // Against the text's own painted height, not merely "taller than
      // before" — a cap that let it grow by a part-line would pass that.
      final painted = tester
          .renderObject<RenderBox>(
            find.byKey(const Key('compose-caption-text')),
          )
          .size
          .height;
      expect(captionBoxHeight(tester), greaterThan(collapsed));
      expect(captionBoxHeight(tester), greaterThanOrEqualTo(painted));
    });

    testWidgets('collapsing shrinks it back', (tester) async {
      final body = List.generate(20, (i) => 'line $i').join('\n');
      await _pump(tester, initialBody: body, hasPhoto: true);
      final collapsed = captionBoxHeight(tester);

      await tester.tap(find.byKey(const Key('compose-caption-expand')));
      await tester.pump();

      // Expanding pushes the control past the panel, which is the point —
      // the panel scrolls to reach it.
      await tester.ensureVisible(
        find.byKey(const Key('compose-caption-expand')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('compose-caption-expand')));
      await tester.pump();

      expect(captionBoxHeight(tester), closeTo(collapsed, 0.5));
    });

    testWidgets('text that fits its box offers no expand', (tester) async {
      // No photo, so the caption has the panel to itself and a few lines
      // sit well inside it.
      await _pump(tester, initialBody: 'one\ntwo\nthree');

      expect(find.byKey(const Key('compose-caption-expand')), findsNothing);
    });

    testWidgets('tapping the collapsed caption enters editing', (tester) async {
      await _pump(tester, initialBody: 'short caption');
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
    });

    // ── Caption: editing ─────────────────────────────────────────────────────

    testWidgets('editing floats over the form rather than replacing it', (
      tester,
    ) async {
      await _pump(tester, onAdjustPin: () {});
      expect(
        find.byKey(const Key('compose-adjust-pin-button')),
        findsOneWidget,
      );
      expect(find.text('Save draft'), findsOneWidget);

      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();

      // The form stays behind the editing overlay, blurred but present — the
      // post you are writing into shouldn't vanish while you write it.
      expect(
        find.byKey(const Key('compose-adjust-pin-button')),
        findsOneWidget,
      );
      expect(find.text('Save draft'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsOneWidget);
    });

    testWidgets('editing shows no second copy of the caption behind it', (
      tester,
    ) async {
      await _pump(tester, initialBody: 'a caption');
      expect(find.byKey(const Key('compose-caption-text')), findsOneWidget);

      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();

      // Two views of the same text read as two separate inputs.
      expect(find.byKey(const Key('compose-caption-text')), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('tapping inside the editing box keeps the keyboard up', (
      tester,
    ) async {
      await _pump(tester, initialBody: 'a caption');
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();

      // Moving the cursor must not read as a tap outside the input.
      await tester.tap(find.byType(TextField));
      await tester.pump();

      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets(
      // The selection toolbar renders in the root overlay, outside the box's
      // bounds; without the group id a tap on Copy dismisses the keyboard.
      'the dismiss region shares the group the selection toolbar belongs to',
      (tester) async {
        await _pump(tester, initialBody: 'a caption');
        await tester.tap(find.byKey(const Key('compose-caption-box')));
        await tester.pump();

        final region = tester.widget<TapRegion>(
          find
              .ancestor(
                of: find.byType(TextField),
                matching: find.byType(TapRegion),
              )
              .first,
        );
        expect(region.groupId, EditableText);
      },
    );

    testWidgets('tapping outside the box but inside the panel is a Done', (
      tester,
    ) async {
      await _pump(tester, initialBody: 'a caption');
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);

      await tester.tapAt(const Offset(200, 60));
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsNothing);
    });

    // ── Caption: live change callback ──────────────────────────────────────

    testWidgets('onBodyChanged fires on every keystroke while editing', (
      tester,
    ) async {
      final seen = <String>[];
      await _pump(tester, onBodyChanged: seen.add);
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'hi');

      expect(seen, ['hi']);
    });

    testWidgets('a null onBodyChanged is simply not called', (tester) async {
      await _pump(tester);
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();

      // No callback wired -- typing must not throw for want of one.
      await tester.enterText(find.byType(TextField), 'hi');
    });

    // ── Caption: length ──────────────────────────────────────────────────────

    testWidgets('the remaining count shows the whole time you are editing', (
      tester,
    ) async {
      await _pump(tester, initialBody: 'short');
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();

      final count = tester.widget<Text>(
        find.byKey(const Key('compose-caption-remaining')),
      );
      expect(count.data, '${kComposeMaxBodyLength - 'short'.length}');
    });

    testWidgets('over the limit the count goes negative', (tester) async {
      await _pump(tester, initialBody: 'short');
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();

      await tester.enterText(
        find.byType(TextField),
        'a' * (kComposeMaxBodyLength + 5),
      );
      await tester.pump();

      final count = tester.widget<Text>(
        find.byKey(const Key('compose-caption-remaining')),
      );
      expect(count.data, '-5');
    });

    testWidgets(
      // The server counts scalar values, so an emoji is one character there.
      // Counting UTF-16 units would refuse a body the server would accept.
      'an emoji counts as one character, the way the server counts it',
      (tester) async {
        expect(bodyLength('😀'), 1);
        expect('😀'.length, 2);
      },
    );

    testWidgets('publishing over the limit is refused with the overage', (
      tester,
    ) async {
      var published = false;
      await _pump(
        tester,
        initialBody: 'a' * (kComposeMaxBodyLength + 3),
        onPublish: (_, _) => published = true,
      );

      await tester.tap(find.text('Publish'));
      await tester.pumpAndSettle();

      expect(published, isFalse);
      expect(find.textContaining('3 characters too long'), findsOneWidget);
    });

    testWidgets('editing shows no always-visible Done outside of it', (
      tester,
    ) async {
      await _pump(tester);
      expect(find.text('Done'), findsNothing);
    });

    testWidgets('editing shows a Done control that dismisses the keyboard', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();

      expect(find.text('Done'), findsOneWidget);
      final editable = tester.widget<EditableText>(find.byType(EditableText));
      expect(editable.focusNode.hasFocus, isTrue);

      await tester.tap(find.text('Done'));
      await tester.pump();

      expect(editable.focusNode.hasFocus, isFalse);
      expect(find.text('Done'), findsNothing);
    });

    testWidgets('Done dismisses the keyboard without publishing', (
      tester,
    ) async {
      var published = false;
      await _pump(tester, onPublish: (_, _) => published = true);
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pump();

      await tester.tap(find.text('Done'));
      await tester.pump();

      expect(published, isFalse);
    });

    testWidgets('the return key stays a newline, not a submit action', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.textInputAction, isNot(TextInputAction.done));
    });

    testWidgets('tapping blank space dismisses the keyboard', (tester) async {
      await _pump(tester);
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      final editable = tester.widget<EditableText>(find.byType(EditableText));
      expect(editable.focusNode.hasFocus, isTrue);

      // Tap somewhere structurally outside the caption/editor area.
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();

      expect(editable.focusNode.hasFocus, isFalse);
    });

    // ── Keystroke cost ───────────────────────────────────────────────────────

    testWidgets('typing does not rebuild the close chrome button', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();

      final before = tester.widget(find.byKey(const Key('panel-chrome-close')));

      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pump();

      final after = tester.widget(find.byKey(const Key('panel-chrome-close')));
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

      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pump();
      await tester.tap(find.text('Done'));
      await tester.pump();
      expect(publish().onPressed, isNotNull);

      await tester.tap(find.byKey(const Key('compose-caption-box')));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '   ');
      await tester.pump();
      await tester.tap(find.text('Done'));
      await tester.pump();
      expect(publish().onPressed, isNull);
    });
  });
}
