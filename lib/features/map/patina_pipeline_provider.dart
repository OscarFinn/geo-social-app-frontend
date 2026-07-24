/// Dev-facing patina pipeline selector (`docs/patina-vector-plan.md`,
/// "map_screen integration"): chooses whether `map_screen` drives the far-
/// cell repaint through the bitmap compositor or the vector-shard pipeline,
/// or neither. Not a shipped user setting — a `--dart-define=PATINA_PIPELINE=
/// vector` switch for the device parity pass, deleted in the strip lot
/// (`docs/patina-vector-plan.md` lot 9) once vector is the only pipeline.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

enum PatinaPipeline { bitmap, vector, off }

const String _patinaPipelineEnv = String.fromEnvironment(
  'PATINA_PIPELINE',
  defaultValue: 'bitmap',
);

/// Resolves a `PATINA_PIPELINE` value to a [PatinaPipeline] — pure so a test
/// can exercise every input without depending on `String.fromEnvironment`'s
/// compile-time value. Anything other than `vector`/`off` (including unset)
/// resolves to [PatinaPipeline.bitmap].
PatinaPipeline resolvePatinaPipeline(String value) => switch (value) {
  'vector' => PatinaPipeline.vector,
  'off' => PatinaPipeline.off,
  _ => PatinaPipeline.bitmap,
};

final patinaPipelineProvider = Provider<PatinaPipeline>(
  (ref) => resolvePatinaPipeline(_patinaPipelineEnv),
  name: 'patinaPipeline',
);
