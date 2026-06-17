import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/providers/sources/pin_capture_provider.dart';

ProviderContainer _setup() {
  final c = ProviderContainer();
  addTearDown(c.dispose);
  return c;
}

void main() {
  group('pinCaptureProvider', () {
    test('starts inactive, un-placed, with no position', () {
      final c = _setup();
      final state = c.read(pinCaptureProvider);
      expect(state.active, false);
      expect(state.placed, false);
      expect(state.lat, null);
      expect(state.lng, null);
      expect(state.anchorLat, null);
      expect(state.anchorLng, null);
    });

    test('enter activates and freezes the anchor, still un-placed', () {
      final c = _setup();
      c.read(pinCaptureProvider.notifier).enter(anchorLat: 51.5, anchorLng: -0.1);
      final state = c.read(pinCaptureProvider);
      expect(state.active, true);
      expect(state.placed, false);
      expect(state.anchorLat, 51.5);
      expect(state.anchorLng, -0.1);
      expect(state.lat, null);
      expect(state.lng, null);
    });

    test('place marks the pin down without touching the anchor', () {
      final c = _setup();
      final n = c.read(pinCaptureProvider.notifier);
      n.enter(anchorLat: 51.5, anchorLng: -0.1);
      n.place();
      final state = c.read(pinCaptureProvider);
      expect(state.placed, true);
      expect(state.anchorLat, 51.5);
      expect(state.anchorLng, -0.1);
    });

    test('place is a no-op while inactive', () {
      final c = _setup();
      var count = 0;
      c.listen(pinCaptureProvider, (_, _) => count++);
      c.read(pinCaptureProvider.notifier).place();
      expect(count, 0);
      expect(c.read(pinCaptureProvider).placed, false);
    });

    test('setLatLng records the dropped coordinate while active', () {
      final c = _setup();
      final n = c.read(pinCaptureProvider.notifier);
      n.enter(anchorLat: 51.5, anchorLng: -0.1);
      n.setLatLng(51.5005, -0.0995);
      final state = c.read(pinCaptureProvider);
      expect(state.lat, 51.5005);
      expect(state.lng, -0.0995);
    });

    test('setLatLng is a no-op while inactive', () {
      final c = _setup();
      var count = 0;
      c.listen(pinCaptureProvider, (_, _) => count++);
      c.read(pinCaptureProvider.notifier).setLatLng(51.5, -0.1);
      expect(count, 0);
      expect(c.read(pinCaptureProvider).lat, null);
    });

    test('exit clears capture back to the initial state', () {
      final c = _setup();
      final n = c.read(pinCaptureProvider.notifier);
      n.enter(anchorLat: 51.5, anchorLng: -0.1);
      n.place();
      n.setLatLng(51.5, -0.1);
      n.exit();
      final state = c.read(pinCaptureProvider);
      expect(state.active, false);
      expect(state.placed, false);
      expect(state.lat, null);
      expect(state.anchorLat, null);
    });

    test('exit is a no-op when already at initial state', () {
      final c = _setup();
      var count = 0;
      c.listen(pinCaptureProvider, (_, _) => count++);
      c.read(pinCaptureProvider.notifier).exit();
      expect(count, 0);
    });
  });

  group('PinCaptureState equality', () {
    test('equal when all fields match', () {
      const a = PinCaptureState(active: true, placed: true, lat: 1, lng: 2);
      const b = PinCaptureState(active: true, placed: true, lat: 1, lng: 2);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('not equal when a field differs', () {
      const a = PinCaptureState(active: true, placed: true, lat: 1, lng: 2);
      const b = PinCaptureState(active: true, placed: false, lat: 1, lng: 2);
      expect(a == b, false);
    });
  });
}
