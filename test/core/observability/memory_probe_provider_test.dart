import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/memory_probe.dart';
import 'package:geo_social/core/observability/memory_probe_provider.dart';

void main() {
  test('the same container always resolves the same instance', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final a = container.read(memoryProbeProvider);
    final b = container.read(memoryProbeProvider);

    expect(a, same(b));
    expect(a, isA<MemoryProbe>());
  });

  test('separate containers get separate instances', () {
    final containerA = ProviderContainer();
    final containerB = ProviderContainer();
    addTearDown(containerA.dispose);
    addTearDown(containerB.dispose);

    expect(
      containerA.read(memoryProbeProvider),
      isNot(same(containerB.read(memoryProbeProvider))),
    );
  });
}
