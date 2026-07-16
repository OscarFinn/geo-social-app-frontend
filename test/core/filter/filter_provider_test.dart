import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/models/post_type.dart';

ProviderContainer _setup() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('FilterNotifier', () {
    test('defaults to an inactive FilterState', () {
      final c = _setup();
      expect(c.read(filterProvider), const FilterState());
    });

    test('setLens sets the lens', () {
      final c = _setup();
      c.read(filterProvider.notifier).setLens(const TimeOfDayLens(0, 60));
      expect(c.read(filterProvider).lens, const TimeOfDayLens(0, 60));
    });

    test('setLens(null) clears the lens', () {
      final c = _setup();
      final notifier = c.read(filterProvider.notifier);
      notifier.setLens(const TimeOfDayLens(0, 60));
      notifier.setLens(null);
      expect(c.read(filterProvider).lens, isNull);
    });

    test('setPeople sets the people scope', () {
      final c = _setup();
      c.read(filterProvider.notifier).setPeople(PeopleScope.friends);
      expect(c.read(filterProvider).people, PeopleScope.friends);
    });

    test('setPostType sets and clears the post type', () {
      final c = _setup();
      final notifier = c.read(filterProvider.notifier);
      notifier.setPostType(PostType.album);
      expect(c.read(filterProvider).postType, PostType.album);
      notifier.setPostType(null);
      expect(c.read(filterProvider).postType, isNull);
    });

    test('reset returns to the default state', () {
      final c = _setup();
      final notifier = c.read(filterProvider.notifier);
      notifier.setLens(const TimeOfDayLens(0, 60));
      notifier.setPeople(PeopleScope.mine);
      notifier.setPostType(PostType.camera);
      notifier.reset();
      expect(c.read(filterProvider), const FilterState());
    });
  });
}
