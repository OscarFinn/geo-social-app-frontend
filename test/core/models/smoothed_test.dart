import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/smoothed.dart';

void main() {
  group('Smoothed', () {
    test('value is unset before any sample', () {
      final s = Smoothed(0.3);
      expect(s.value, isNull);
    });

    test(
      'first sample sets the value directly, not averaged against a seed',
      () {
        final s = Smoothed(0.3);
        s.add(10);
        expect(s.value, 10.0);
      },
    );

    test('later samples blend with the previous value at alpha', () {
      final s = Smoothed(0.25);
      s.add(10);
      s.add(20);
      // 0.25 * 20 + 0.75 * 10 = 12.5
      expect(s.value, closeTo(12.5, 1e-9));
    });

    test('a chain of samples compounds the blend', () {
      final s = Smoothed(0.5);
      s.add(10); // 10
      s.add(20); // 0.5*20 + 0.5*10 = 15
      s.add(30); // 0.5*30 + 0.5*15 = 22.5
      expect(s.value, closeTo(22.5, 1e-9));
    });

    test('reset clears back to unset, so the next sample is not averaged', () {
      final s = Smoothed(0.3);
      s.add(10);
      s.add(20);
      s.reset();
      expect(s.value, isNull);

      s.add(5);
      expect(s.value, 5.0);
    });
  });
}
