/// The compose panel with a keyboard up.
///
/// The whole editing surface is defined by where the text lands relative to
/// the keyboard, and nothing else in the suite raises one — so a rebuild can
/// report every other test green while the field renders underneath the
/// keyboard, invisible.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';

/// Logical px of a typical phone keyboard. Only its presence matters to the
/// assertions below, which all measure against the line it puts on screen.
const double _kKeyboardHeight = 336;
const Size _kScreen = Size(390, 844);

class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationCachePath() async => Directory.systemTemp.path;
}

/// Tears the tree down so the compose form's own timers finish inside the
/// test, rather than tripping the pending-timer check at teardown.
Future<void> _drainComposeForm(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 1));
}

/// Opens compose and taps into the caption, leaving the keyboard raised.
Future<void> _openEditingWithKeyboard(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: MapScreen(cacheDirResolver: () async => 'test-cache-dir'),
      ),
    ),
  );
  await tester.pump();

  container.read(createPostProvider.notifier).beginCreate();
  container.read(createPostProvider.notifier).commitPin(51.5, -0.1);
  container.read(panelStackProvider.notifier).push(const CreatePostEntry());
  await tester.pumpAndSettle();

  await tester.tap(find.byKey(const Key('compose-caption-box')));
  await tester.pumpAndSettle();

  tester.view.viewInsets = const FakeViewPadding(bottom: _kKeyboardHeight);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
    PathProviderPlatform.instance = _FakePathProvider();
  });

  group('compose caption with the keyboard up', () {
    late ProviderContainer container;

    setUp(() {
      container = ProviderContainer();
      addTearDown(container.dispose);
    });

    testWidgets('the field sits above the keyboard, not behind it', (
      tester,
    ) async {
      tester.view.physicalSize = _kScreen;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);

      await _openEditingWithKeyboard(tester, container);

      final keyboardTop = _kScreen.height - _kKeyboardHeight;
      final field = tester.getRect(find.byType(TextField));

      expect(
        field.bottom,
        lessThanOrEqualTo(keyboardTop),
        reason:
            'the field is underneath the keyboard, so you cannot see what '
            'you are typing',
      );
      expect(field.top, greaterThanOrEqualTo(0));
      await _drainComposeForm(tester);
    });

    testWidgets('the field starts around one line, not full height', (
      tester,
    ) async {
      tester.view.physicalSize = _kScreen;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);

      await _openEditingWithKeyboard(tester, container);

      final field = tester.getRect(find.byType(TextField));
      final strip = _kScreen.height - _kKeyboardHeight;

      // An empty caption has one line in it. Anything approaching the full
      // strip means it opened at its maximum instead of growing into it.
      expect(
        field.height,
        lessThan(strip / 3),
        reason: 'an empty caption should not open at full height',
      );
      await _drainComposeForm(tester);
    });

    testWidgets('typing more lines grows the field upward', (tester) async {
      tester.view.physicalSize = _kScreen;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);

      await _openEditingWithKeyboard(tester, container);
      final before = tester.getRect(find.byType(TextField));

      await tester.enterText(
        find.byType(TextField),
        'one\ntwo\nthree\nfour\nfive',
      );
      await tester.pumpAndSettle();
      final after = tester.getRect(find.byType(TextField));

      expect(after.height, greaterThan(before.height));
      expect(
        after.bottom,
        closeTo(before.bottom, 1.0),
        reason: 'it should grow upward, keeping its footing on the keyboard',
      );
      expect(
        after.bottom,
        lessThanOrEqualTo(_kScreen.height - _kKeyboardHeight),
      );
      await _drainComposeForm(tester);
    });
  });
}
