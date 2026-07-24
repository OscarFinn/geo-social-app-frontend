import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'memory_probe.dart';

/// The one [MemoryProbe] instance shared by every feature that registers its
/// own gauges (e.g. a cache's live byte total) against app-wide RSS
/// instrumentation — one probe per container, so every gauge lands in the
/// same [MemoryProbe.snapshot].
final memoryProbeProvider = Provider<MemoryProbe>(
  (ref) => MemoryProbe(),
  name: 'memoryProbe',
);
