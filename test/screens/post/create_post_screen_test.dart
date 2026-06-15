import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/models/visibility.dart' as post_visibility;
import 'package:geo_social/providers/sources/auth_provider.dart';
import 'package:geo_social/screens/post/create_post_screen.dart';
import 'package:geo_social/utils/geo_utils.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

// Mounts the post form directly at a known position, bypassing the map step.
Widget buildPostForm(
  LatLng position, {
  Future<void> Function(
          String body,
          LatLng position,
          post_visibility.Visibility visibility,
          bool publish)?
      onSubmit,
}) {
  return ProviderScope(
    overrides: [
      authProvider.overrideWith(() {
        final n = AuthNotifier();
        return n;
      }),
    ],
    child: MaterialApp(
      home: PostFormStep(
        position: position,
        onBack: () {},
        onSubmit: onSubmit ?? (_, _, _, _) async {},
      ),
    ),
  );
}

void main() {
  setUpAll(() => dotenv.loadFromString(envString: 'MAPTILER_API_KEY=test\nAPI_BASE_URL=http://localhost:3000'));

  // ── Pure function tests ────────────────────────────────────────────────────

  test('geoPixelRadius returns sensible value at zoom 18 and UK latitude', () {
    final r = geoPixelRadius(25, 18, 51.5);
    expect(r, greaterThan(50));
    expect(r, lessThan(100));
  });

  group('clampToCircle', () {
    test('offset within radius is returned unchanged', () {
      const center = Offset(100, 100);
      const offset = Offset(105, 105);
      expect(clampToCircle(offset, center, 20), equals(offset));
    });

    test('offset exactly on boundary is returned unchanged', () {
      const center = Offset(0, 0);
      const offset = Offset(20, 0);
      expect(clampToCircle(offset, center, 20), equals(offset));
    });

    test('offset outside radius is clamped to boundary distance', () {
      const center = Offset(0, 0);
      const offset = Offset(100, 0);
      final result = clampToCircle(offset, center, 50);
      expect((result - center).distance, closeTo(50, 0.001));
    });

    test('clamped offset preserves direction toward original point', () {
      const center = Offset(0, 0);
      const offset = Offset(30, 40); // 50px from center, direction (0.6, 0.8)
      final result = clampToCircle(offset, center, 25);
      expect((result - center).distance, closeTo(25, 0.001));
      expect(result.dx, closeTo(15, 0.001)); // 25 × 0.6
      expect(result.dy, closeTo(20, 0.001)); // 25 × 0.8
    });
  });

  group('discoveryCountRange', () {
    test('count 1 → 1-10', () => expect(discoveryCountRange(1), '1-10'));
    test('count 10 → 1-10', () => expect(discoveryCountRange(10), '1-10'));
    test('count 11 → 11-100', () => expect(discoveryCountRange(11), '11-100'));
    test('count 100 → 11-100', () => expect(discoveryCountRange(100), '11-100'));
    test('count 101 → 101-1000', () => expect(discoveryCountRange(101), '101-1000'));
    test('count 1000 → 101-1000', () => expect(discoveryCountRange(1000), '101-1000'));
    test('count 1001 → 1001-10000', () => expect(discoveryCountRange(1001), '1001-10000'));
    test('count 10000 → 1001-10000', () => expect(discoveryCountRange(10000), '1001-10000'));
    test('count 10001 → 10001-100000', () => expect(discoveryCountRange(10001), '10001-100000'));
  });

  // ── Widget tests ───────────────────────────────────────────────────────────

  const position = LatLng(51.5074, -0.1278);

  testWidgets('post button disabled when body is empty', (tester) async {
    await tester.pumpWidget(buildPostForm(position));
    final button = tester.widget<ElevatedButton>(find.byKey(const Key('post-button')));
    expect(button.onPressed, isNull);
  });

  testWidgets('draft button enabled when body is empty', (tester) async {
    await tester.pumpWidget(buildPostForm(position));
    final button = tester.widget<TextButton>(find.byKey(const Key('draft-button')));
    expect(button.onPressed, isNotNull);
  });

  testWidgets('draft calls onSubmit with empty body and publish: false', (tester) async {
    String? submittedBody;
    bool? publishValue;
    await tester.pumpWidget(buildPostForm(
      position,
      onSubmit: (body, _, _, publish) async {
        submittedBody = body;
        publishValue = publish;
      },
    ));

    await tester.tap(find.byKey(const Key('draft-button')));
    await tester.pump();

    expect(submittedBody, '');
    expect(publishValue, false);
  });

  testWidgets('post button enabled when body has text', (tester) async {
    await tester.pumpWidget(buildPostForm(position));
    await tester.enterText(find.byKey(const Key('body-field')), 'hello world');
    await tester.pump();
    final button = tester.widget<ElevatedButton>(find.byKey(const Key('post-button')));
    expect(button.onPressed, isNotNull);
  });

  testWidgets('character counter decrements as text is entered', (tester) async {
    await tester.pumpWidget(buildPostForm(position));
    expect(find.text('500'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('body-field')), 'hi');
    await tester.pump();
    expect(find.text('498'), findsOneWidget);
  });

  testWidgets('onBack is called when back button tapped', (tester) async {
    var backCalled = false;
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: PostFormStep(
          position: position,
          onBack: () => backCalled = true,
          onSubmit: (_, _, _, _) async {},
        ),
      ),
    ));
    await tester.tap(find.byIcon(Icons.arrow_back));
    expect(backCalled, isTrue);
  });

  testWidgets('submit calls onSubmit with body and position', (tester) async {
    String? submittedBody;
    LatLng? submittedPosition;

    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: PostFormStep(
          position: position,
          onBack: () {},
          onSubmit: (body, pos, _, _) async {
            submittedBody = body;
            submittedPosition = pos;
          },
        ),
      ),
    ));

    await tester.enterText(find.byKey(const Key('body-field')), 'test post');
    await tester.pump();
    await tester.tap(find.byKey(const Key('post-button')));
    await tester.pump();

    expect(submittedBody, 'test post');
    expect(submittedPosition, position);
  });

  testWidgets('visibility defaults to public', (tester) async {
    post_visibility.Visibility? submitted;
    await tester.pumpWidget(buildPostForm(
      position,
      onSubmit: (_, _, visibility, _) async => submitted = visibility,
    ));

    await tester.enterText(find.byKey(const Key('body-field')), 'hello');
    await tester.pump();
    await tester.tap(find.byKey(const Key('post-button')));
    await tester.pump();

    expect(submitted, post_visibility.Visibility.public);
  });

  testWidgets('selecting private passes Visibility.private to onSubmit',
      (tester) async {
    post_visibility.Visibility? submitted;
    await tester.pumpWidget(buildPostForm(
      position,
      onSubmit: (_, _, visibility, _) async => submitted = visibility,
    ));

    await tester.tap(find.text('Private'));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('body-field')), 'hello');
    await tester.pump();
    await tester.tap(find.byKey(const Key('post-button')));
    await tester.pump();

    expect(submitted, post_visibility.Visibility.private);
  });

  testWidgets('Save as draft calls onSubmit with publish: false', (tester) async {
    bool? publishValue;
    await tester.pumpWidget(buildPostForm(
      position,
      onSubmit: (_, _, _, publish) async => publishValue = publish,
    ));

    await tester.enterText(find.byKey(const Key('body-field')), 'draft text');
    await tester.pump();
    await tester.tap(find.byKey(const Key('draft-button')));
    await tester.pump();

    expect(publishValue, false);
  });

  testWidgets('Post button calls onSubmit with publish: true', (tester) async {
    bool? publishValue;
    await tester.pumpWidget(buildPostForm(
      position,
      onSubmit: (_, _, _, publish) async => publishValue = publish,
    ));

    await tester.enterText(find.byKey(const Key('body-field')), 'post text');
    await tester.pump();
    await tester.tap(find.byKey(const Key('post-button')));
    await tester.pump();

    expect(publishValue, true);
  });
}
