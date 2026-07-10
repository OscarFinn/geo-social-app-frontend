#!/usr/bin/env bash
# Re-vendors the binary codec golden fixtures from the backend repo, which is
# the source of truth for them (they're generated alongside the Rust encoder
# tests). Run this after the backend fixture set changes.
set -euo pipefail

frontend_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
backend_fixtures="$frontend_root/../backend/tests/fixtures/codec"
dest="$frontend_root/test/fixtures/codec"

if [[ ! -d "$backend_fixtures" ]]; then
  echo "error: backend fixtures not found at $backend_fixtures" >&2
  echo "expected the backend repo checked out as a sibling of frontend/" >&2
  exit 1
fi

mkdir -p "$dest"
rm -f "$dest"/*.bin "$dest"/*.json
cp "$backend_fixtures"/*.bin "$backend_fixtures"/*.json "$dest"/

count=$(find "$dest" -name '*.bin' | wc -l | tr -d ' ')
echo "synced $count fixture pairs into $dest"
