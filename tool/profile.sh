#!/usr/bin/env bash
# Marker-load profiling run. Writes ../logviewer/logs/<date>_<label>_<sha>.jsonl.
#
# Usage: tool/profile.sh [label] [moves] [speed] [device-id]
#   tool/profile.sh                          # baseline, all, 1x, default device
#   tool/profile.sh floor-0 rotations 2      # named sweep, one section, 2x speed
#   tool/profile.sh baseline all 1 1B231FDF6 # explicit device (adb serial / sim id)
#
# MODE=debug tool/profile.sh ...             # sim runs (profile mode needs a
#                                            # physical device)
# KEEP_APP=1 tool/profile.sh ...             # leave the app installed after
#                                            # the run (default: `flutter
#                                            # drive` stops AND uninstalls it,
#                                            # on simulator and physical
#                                            # device alike)
set -euo pipefail
cd "$(dirname "$0")/.."

LABEL="${1:-baseline}"
MOVES="${2:-all}"
SPEED="${3:-1}"
DEVICE="${4:-}"
MODE="--${MODE:-profile}"

ARGS=(
  --driver=test_driver/marker_profile_driver.dart
  --target=integration_test/marker_profile_test.dart
  "$MODE"
  --dart-define=MARKER_PROFILE=true
  --dart-define=RUN_LABEL="$LABEL"
  --dart-define=MOVES="$MOVES"
  --dart-define=SPEED="$SPEED"
  --dart-define=RUN_FRONTEND_SHA="$(git rev-parse --short HEAD)"
  --dart-define=RUN_FRONTEND_DIRTY="$([[ -n $(git status --porcelain) ]] && echo true || echo false)"
  --dart-define=RUN_MAP_PATINA_SHA="$(git -C ../map-patina rev-parse --short HEAD)"
  --dart-define=RUN_MAP_PATINA_DIRTY="$([[ -n $(git -C ../map-patina status --porcelain) ]] && echo true || echo false)"
)
if [[ -n "$DEVICE" ]]; then
  ARGS+=(-d "$DEVICE" --dart-define=RUN_DEVICE="$DEVICE")
fi
if [[ "${KEEP_APP:-0}" == "1" ]]; then
  ARGS+=(--keep-app-running)
fi

flutter drive "${ARGS[@]}"

echo
echo "newest run file:"
ls -t ../logviewer/logs/*.jsonl | head -1
