/// Test seam for driving `MapScreen`'s mounted [MapPatina] under
/// `flutter_tester`: installs a [MapBindings] fake and attaches a "live"
/// engine via the lifecycle channel. Copied from
/// `package:map_patina/src/testing.dart`'s own documented recipe rather than
/// imported — that package can't ship a pump helper of its own (`flutter_test`
/// is only a dev_dependency there, so nothing under its `lib/` may import it).
///
/// This file lives under `test/`, so assigning [MapBindings.instance] here
/// needs no `// ignore: invalid_use_of_visible_for_testing_member` — the
/// analyzer's `@visibleForTesting` check only flags the assignment outside a
/// `test/`-path or `_test.dart`-suffixed file.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:map_patina/map_patina.dart';
import 'package:map_patina/testing.dart';

/// Mirrors `map_view.dart`'s private `_lifecycleChannelName` by hand — same
/// convention `package:map_patina/src/testing.dart`'s own doc comment uses.
const String kMapPatinaLifecycleChannel = 'patina-map/lifecycle';

/// Non-null sentinel engine handle [attachMapPatinaEngine] sends by default —
/// an address a real engine would never occupy.
const int kSentinelMapPatinaEnginePtr = 0x5A5A5A5A;

/// Installs [bindings] (default a fresh [RecordingMapBindings]) as
/// [MapBindings.instance], then — unless [attachEngine] is false — sends
/// `engineCreated` on the lifecycle channel with [enginePtr]/[textureId] and
/// settles with one extra pump. Call after the widget carrying a mounted
/// [MapPatina] has already been pumped: unlike the engine package's own
/// `pumpMapPatina`, this doesn't pump the widget itself, since the host
/// app's screen carries its own (heavier) pump sequence.
Future<void> attachMapPatinaEngine(
  WidgetTester tester, {
  MapBindings? bindings,
  bool attachEngine = true,
  int enginePtr = kSentinelMapPatinaEnginePtr,
  int textureId = 0,
}) async {
  MapBindings.instance = bindings ?? RecordingMapBindings();
  if (!attachEngine) return;
  await sendMapPatinaLifecycle(tester, 'engineCreated', {
    'enginePtr': enginePtr,
    'textureId': textureId,
  });
  await tester.pump();
}

/// Sends [method]/[args] on the lifecycle channel — the same recipe
/// [attachMapPatinaEngine] uses for `engineCreated`, exposed separately for a
/// test that needs a second lifecycle event (e.g. `surfaceDestroyed`) after
/// the initial attach.
Future<void> sendMapPatinaLifecycle(
  WidgetTester tester,
  String method,
  Map<String, Object?> args,
) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    kMapPatinaLifecycleChannel,
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
    (_) {},
  );
}
