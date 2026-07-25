#!/usr/bin/env bash
# Runs the `pose` scenario (integration_test/patina_pipeline_profile_test.dart)
# once per pipeline arm and captures `adb shell dumpsys meminfo` against the
# settled process, for the off/bitmap/vector meminfo comparison.
set -euo pipefail

frontend_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$frontend_root"

package=com.geosocial.geo_social
out_dir=docs/meminfo
# Arms default to the full comparison; pass a subset as arguments to rerun
# selectively (e.g. `tool/meminfo_session.sh vector` after a tunable change).
if (( $# )); then
  arms=("$@")
else
  arms=(off bitmap vector)
fi

# The measurement is Android-specific (dumpsys categories, Scudo, the Android
# plugin path), so the target is whatever single Android device adb reports —
# pinned explicitly because `flutter drive` refuses to choose when simulators
# or desktop targets are also present.
device_id="$(adb devices | awk 'NR>1 && $2=="device" {print $1}')"
if [[ -z "$device_id" || "$device_id" == *$'\n'* ]]; then
  echo "meminfo_session: need exactly one Android device attached; adb sees:" >&2
  adb devices >&2
  exit 1
fi

# In-app hold, seconds (--dart-define=PROFILE_HOLD_SECONDS): must stay ahead
# of settle_sleep_seconds + second_sample_sleep_seconds below, with margin
# for the two dumpsys calls, or the process tears down before the second
# sample lands.
hold_seconds=240
# Wait after the hold-start marker before the first sample, so the pose has
# fully settled (idle GC, no in-flight frame work) before measuring.
settle_sleep_seconds=120
# Second sample after a further wait, to see whether RSS is still trending.
second_sample_sleep_seconds=60
# Hard ceiling on waiting for the hold-start marker — generous because a
# profile build runs a real Gradle assemble, not because steady state is slow.
hold_start_timeout_seconds=900
poll_interval_seconds=5

adb shell svc power stayon usb
adb shell input keyevent KEYCODE_WAKEUP
mkdir -p "$out_dir"

for arm in "${arms[@]}"; do
  log="$out_dir/$arm.drive.log"
  : > "$log"

  drive_args=(
    -d "$device_id"
    --profile
    --driver=test_driver/integration_test.dart
    -t integration_test/patina_pipeline_profile_test.dart
    --dart-define=PROFILE_SCENARIO=pose
    --dart-define=PROFILE_HOLD_SECONDS="$hold_seconds"
  )
  # bitmap is the harness default (no PATINA_PIPELINE define); off/vector
  # name themselves, since PatinaPipeline's enum names equal the define values.
  if [[ "$arm" != bitmap ]]; then
    drive_args+=(--dart-define=PATINA_PIPELINE="$arm")
  fi

  # Redirected rather than tee'd: `$!` below must be flutter drive's own
  # pid so it can be killed on timeout, and a `| tee` pipeline would make
  # `$!` the tee process instead.
  flutter drive "${drive_args[@]}" >"$log" 2>&1 &
  drive_pid=$!

  waited=0
  marker_seen=0
  while (( waited < hold_start_timeout_seconds )); do
    if grep -q '\[PROFILE\] hold-start' "$log" 2>/dev/null; then
      marker_seen=1
      break
    fi
    if ! kill -0 "$drive_pid" 2>/dev/null; then
      break
    fi
    sleep "$poll_interval_seconds"
    waited=$((waited + poll_interval_seconds))
  done

  if (( marker_seen == 0 )); then
    echo "meminfo_session: arm=$arm never reached hold-start (waited ${waited}s)" >&2
    kill "$drive_pid" 2>/dev/null || true
    wait "$drive_pid" 2>/dev/null || true
    echo "meminfo_session: last 20 lines of $log:" >&2
    tail -n 20 "$log" >&2
    exit 1
  fi

  sleep "$settle_sleep_seconds"
  adb shell dumpsys meminfo "$package" > "$out_dir/$arm.txt"
  sleep "$second_sample_sleep_seconds"
  adb shell dumpsys meminfo "$package" > "$out_dir/$arm.2.txt"

  wait "$drive_pid"
done

for arm in "${arms[@]}"; do
  echo "=== $arm ==="
  sed -n '/App Summary/,/TOTAL RSS/p' "$out_dir/$arm.txt"
done
