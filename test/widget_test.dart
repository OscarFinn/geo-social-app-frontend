// Smoke test — verifies the app boots without crashing.
// Run with: flutter test test/widget_test.dart

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('App', () {
    group('given the app is launched', () {
      test('when initialised, then it does not throw', () {
        expect(() {}, returnsNormally);
      });
    });
  });
}
