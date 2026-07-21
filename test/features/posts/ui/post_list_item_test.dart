import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/posts/ui/post_list_item.dart';

import '../../../support/fixtures.dart';

final _post = buildPost(userId: 'u1', username: 'alice');

Future<void> _pump(
  WidgetTester tester, {
  VoidCallback? onTap,
  void Function(String userId)? onAuthorTap,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: PostListItem(
            post: _post,
            onTap: onTap ?? () {},
            onAuthorTap: onAuthorTap,
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('tapping author area calls onAuthorTap with post userId', (
    tester,
  ) async {
    String? tappedId;
    bool itemTapped = false;
    await _pump(
      tester,
      onTap: () => itemTapped = true,
      onAuthorTap: (id) => tappedId = id,
    );

    await tester.tap(find.byKey(const Key('author-tap-area')));
    await tester.pump();

    expect(tappedId, 'u1');
    expect(itemTapped, isFalse);
  });

  testWidgets('tapping body text calls onTap not onAuthorTap', (tester) async {
    bool authorTapped = false;
    bool itemTapped = false;
    await _pump(
      tester,
      onTap: () => itemTapped = true,
      onAuthorTap: (_) => authorTapped = true,
    );

    await tester.tap(find.text('body'));
    await tester.pump();

    expect(itemTapped, isTrue);
    expect(authorTapped, isFalse);
  });

  testWidgets('author-tap-area not present when onAuthorTap is null', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byKey(const Key('author-tap-area')), findsNothing);
  });
}
