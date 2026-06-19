import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/map_director_provider.dart';
import 'package:geo_social/features/map/map_focus_provider.dart';
import 'package:geo_social/features/posts/pin_capture_provider.dart';

import '../../support/fixtures.dart';

void main() {
  group('mapDirectorProvider', () {
    group('lock + content (from pin + stack)', () {
      test('browse → unlocked, content visible, no focal', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final director = container.read(mapDirectorProvider);

        expect(director.locked, isFalse);
        expect(director.contentVisible, isTrue);
        expect(director.focalLat, isNull);
        expect(director.returnOnClose, isFalse);
      });

      test('pin placement → locked, content hidden, returns on close', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container
            .read(pinCaptureProvider.notifier)
            .enter(anchorLat: 51.5, anchorLng: -0.1);

        final director = container.read(mapDirectorProvider);

        expect(director.locked, isTrue);
        expect(director.contentVisible, isFalse);
        expect(director.returnOnClose, isTrue);
      });

      test('panel open → locked, but map content still visible', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(panelStackProvider.notifier).push(const ProfileEntry());

        final director = container.read(mapDirectorProvider);

        expect(director.locked, isTrue);
        expect(director.contentVisible, isTrue);
        expect(director.returnOnClose, isFalse);
      });
    });

    group('focal (from the active panel via mapFocus)', () {
      test('centreOnPost surfaces as the camera target + primary highlight', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container
            .read(mapFocusProvider.notifier)
            .centreOnPost(buildPost(id: 'p1', lat: 51.6, lng: -0.2));

        final director = container.read(mapDirectorProvider);

        expect(director.focalLat, 51.6);
        expect(director.focalLng, -0.2);
        expect(director.primaryId, 'p1');
      });

      test('setHighlight surfaces as the highlight set', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(mapFocusProvider.notifier).setHighlight({'p1', 'p2'});

        final director = container.read(mapDirectorProvider);

        expect(director.highlightIds, {'p1', 'p2'});
      });

      test('pin placement overrides any stale focus', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        container
            .read(mapFocusProvider.notifier)
            .centreOnPost(buildPost(id: 'p1', lat: 51.6, lng: -0.2));

        container
            .read(pinCaptureProvider.notifier)
            .enter(anchorLat: 51.5, anchorLng: -0.1);

        final director = container.read(mapDirectorProvider);

        expect(director.focalLat, isNull);
        expect(director.primaryId, isNull);
        expect(director.highlightIds, isEmpty);
      });
    });

    group('clusterRenderBin', () {
      ClusterEntry clusterEntry({required int openBin}) => ClusterEntry(
            seedId: 's1',
            memberIds: const ['p1'],
            lat: 51.5,
            lng: -0.1,
            seedLat: 51.5,
            seedLng: -0.1,
            openBin: openBin,
          );

      test('null when no panel is open', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        expect(container.read(mapDirectorProvider).clusterRenderBin, isNull);
      });

      test('null for non-cluster panels', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(panelStackProvider.notifier).push(const ProfileEntry());

        expect(container.read(mapDirectorProvider).clusterRenderBin, isNull);
      });

      test('openBin + 1 when a cluster panel is open', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(panelStackProvider.notifier).push(clusterEntry(openBin: 5));

        expect(container.read(mapDirectorProvider).clusterRenderBin, 6);
      });

      test('clamps to kMaxZoomBin', () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container
            .read(panelStackProvider.notifier)
            .push(clusterEntry(openBin: kMaxZoomBin));

        expect(container.read(mapDirectorProvider).clusterRenderBin, kMaxZoomBin);
      });
    });
  });
}
