import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geo_social/features/map/map_focus_provider.dart';

import '../../support/fixtures.dart';

ProviderContainer _container() => ProviderContainer();

void main() {
  group('mapFocusProvider', () {
    test('initial state is empty', () {
      final container = _container();
      addTearDown(container.dispose);

      final state = container.read(mapFocusProvider);

      expect(state.lat, isNull);
      expect(state.lng, isNull);
      expect(state.primaryId, isNull);
      expect(state.highlightIds, isEmpty);
    });

    test('centreOnPost sets centre and primaryId', () {
      final container = _container();
      addTearDown(container.dispose);

      final post = buildPost(id: 'p1', lat: 51.5, lng: -0.1);
      container.read(mapFocusProvider.notifier).centreOnPost(post);

      final state = container.read(mapFocusProvider);
      expect(state.lat, 51.5);
      expect(state.lng, -0.1);
      expect(state.primaryId, 'p1');
      expect(state.highlightIds, isEmpty);
    });

    test('setHighlight sets visible ids without touching centre', () {
      final container = _container();
      addTearDown(container.dispose);

      container.read(mapFocusProvider.notifier).setHighlight({'p1', 'p2'});

      final state = container.read(mapFocusProvider);
      expect(state.highlightIds, {'p1', 'p2'});
      expect(state.primaryId, isNull);
      expect(state.lat, isNull);
    });

    test('clear resets to empty', () {
      final container = _container();
      addTearDown(container.dispose);

      final post = buildPost(id: 'p1', lat: 51.5, lng: -0.1);
      container.read(mapFocusProvider.notifier).centreOnPost(post);
      container.read(mapFocusProvider.notifier).clear();

      final state = container.read(mapFocusProvider);
      expect(state.lat, isNull);
      expect(state.lng, isNull);
      expect(state.primaryId, isNull);
      expect(state.highlightIds, isEmpty);
    });

    test('centreOnPosition sets lat/lng, no zoom, no primaryId', () {
      final container = _container();
      addTearDown(container.dispose);

      container.read(mapFocusProvider.notifier).centreOnPosition(51.5, -0.1);

      final state = container.read(mapFocusProvider);
      expect(state.lat, 51.5);
      expect(state.lng, -0.1);
      expect(state.primaryId, isNull);
      expect(state.highlightIds, isEmpty);
    });

    test('clear does not emit when already empty', () {
      final container = _container();
      addTearDown(container.dispose);

      var emissions = 0;
      container.listen(mapFocusProvider, (_, _) => emissions++);
      container.read(mapFocusProvider.notifier).clear();

      expect(emissions, 0);
    });

    test('centreOnPost overwrites previous state', () {
      final container = _container();
      addTearDown(container.dispose);

      container.read(mapFocusProvider.notifier)
          .centreOnPost(buildPost(id: 'p1', lat: 51.5, lng: -0.1));
      container.read(mapFocusProvider.notifier)
          .centreOnPost(buildPost(id: 'p2', lat: 52.0, lng: -0.2));

      final state = container.read(mapFocusProvider);
      expect(state.primaryId, 'p2');
      expect(state.lat, 52.0);
    });
  });
}
