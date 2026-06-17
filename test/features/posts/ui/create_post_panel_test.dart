import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/posts/pin_capture_provider.dart';
import 'package:geo_social/features/posts/ui/create_post_panel.dart';
import 'package:geo_social/features/posts/ui/visibility_selector.dart';

ProviderContainer _setup() {
  final c = ProviderContainer();
  addTearDown(c.dispose);
  // Mirror the real flow: enter pin mode, then lock in the dropped coordinate
  // (the compose panel's location header reads lat/lng).
  c.read(pinCaptureProvider.notifier).enter(anchorLat: 51.5, anchorLng: -0.1);
  c.read(pinCaptureProvider.notifier).setLatLng(51.5, -0.1);
  return c;
}

Future<void> _pump(
  WidgetTester tester,
  ProviderContainer container, {
  void Function(String body, Visibility visibility)? onSaveDraft,
  void Function(String body, Visibility visibility)? onPublish,
  VoidCallback? onDiscard,
  bool isSubmitting = false,
}) =>
    tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: CreatePostPanel(
              onSaveDraft: onSaveDraft ?? (body, vis) {},
              onPublish: onPublish ?? (body, vis) {},
              onDiscard: onDiscard ?? () {},
              isSubmitting: isSubmitting,
            ),
          ),
        ),
      ),
    );

void main() {
  group('CreatePostPanel', () {
    testWidgets('shows body field, visibility selector, Save draft and Publish', (tester) async {
      final c = _setup();
      await _pump(tester, c);

      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(VisibilitySelector), findsOneWidget);
      expect(find.text('Save draft'), findsOneWidget);
      expect(find.text('Publish'), findsOneWidget);
    });

    testWidgets('shows location header with pin coordinates', (tester) async {
      final c = _setup();
      await _pump(tester, c);

      // The header renders lat/lng from pinCaptureProvider.
      expect(find.text('51.50000, -0.10000'), findsOneWidget);
    });

    testWidgets('Publish is disabled when body is empty', (tester) async {
      final c = _setup();
      await _pump(tester, c);

      final button =
          tester.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'Publish'));
      expect(button.onPressed, isNull);
    });

    testWidgets('Publish is enabled once body is non-empty and calls onPublish with body and visibility',
        (tester) async {
      final c = _setup();
      String? capturedBody;
      Visibility? capturedVis;
      await _pump(tester, c,
          onPublish: (body, vis) {
            capturedBody = body;
            capturedVis = vis;
          });

      await tester.enterText(find.byType(TextField), 'Hello world');
      await tester.pump();
      await tester.tap(find.widgetWithText(ElevatedButton, 'Publish'));

      expect(capturedBody, 'Hello world');
      expect(capturedVis, Visibility.public);
    });

    testWidgets('Save draft is always enabled and calls onSaveDraft with body and visibility',
        (tester) async {
      final c = _setup();
      String? capturedBody;
      Visibility? capturedVis;
      await _pump(tester, c,
          onSaveDraft: (body, vis) {
            capturedBody = body;
            capturedVis = vis;
          });

      await tester.tap(find.text('Save draft'));

      expect(capturedBody, '');
      expect(capturedVis, Visibility.public);
    });

    testWidgets('while submitting, Save draft and Publish are disabled', (tester) async {
      final c = _setup();
      await _pump(tester, c, isSubmitting: true);
      await tester.enterText(find.byType(TextField), 'Hello world');
      await tester.pump();

      final draftButton =
          tester.widget<TextButton>(find.widgetWithText(TextButton, 'Save draft'));
      final publishButton =
          tester.widgetList<ElevatedButton>(find.byType(ElevatedButton)).first;
      expect(draftButton.onPressed, isNull);
      expect(publishButton.onPressed, isNull);
    });

    testWidgets('while submitting, Publish shows a spinner', (tester) async {
      final c = _setup();
      await _pump(tester, c, isSubmitting: true);
      await tester.enterText(find.byType(TextField), 'Hello world');
      await tester.pump();

      expect(find.text('Publish'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('tapping close with empty body calls onDiscard directly', (tester) async {
      final c = _setup();
      var discarded = false;
      await _pump(tester, c, onDiscard: () => discarded = true);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(discarded, isTrue);
    });

    testWidgets('tapping close with non-empty body shows confirm dialog', (tester) async {
      final c = _setup();
      var discarded = false;
      await _pump(tester, c, onDiscard: () => discarded = true);

      await tester.enterText(find.byType(TextField), 'Hello world');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(discarded, isFalse);
      expect(find.byType(AlertDialog), findsOneWidget);
    });

    testWidgets('confirming the discard dialog calls onDiscard', (tester) async {
      final c = _setup();
      var discarded = false;
      await _pump(tester, c, onDiscard: () => discarded = true);

      await tester.enterText(find.byType(TextField), 'Hello world');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      expect(discarded, isTrue);
    });

    testWidgets('cancelling the discard dialog does not call onDiscard', (tester) async {
      final c = _setup();
      var discarded = false;
      await _pump(tester, c, onDiscard: () => discarded = true);

      await tester.enterText(find.byType(TextField), 'Hello world');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(discarded, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });
}
