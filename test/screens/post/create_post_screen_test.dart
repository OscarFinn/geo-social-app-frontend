import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/providers/auth_provider.dart';
import 'package:geo_social/screens/post/create_post_screen.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

// Mounts the post form directly at a known position, bypassing the map step.
Widget buildPostForm(LatLng position) {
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
        onSubmit: (_, __) async {},
      ),
    ),
  );
}

void main() {
  setUpAll(() => dotenv.loadFromString(envString: 'MAPTILER_API_KEY=test\nAPI_BASE_URL=http://localhost:3000'));

  const position = LatLng(51.5074, -0.1278);

  testWidgets('post button disabled when body is empty', (tester) async {
    await tester.pumpWidget(buildPostForm(position));
    final button = tester.widget<ElevatedButton>(find.byKey(const Key('post-button')));
    expect(button.onPressed, isNull);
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
          onSubmit: (_, __) async {},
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
          onSubmit: (body, pos) async {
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
}
