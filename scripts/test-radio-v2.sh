#!/usr/bin/env bash
# Pure radio v2 policies: picker, artist rule, ring mix, vibe and buffer.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/radio-v2-checks"

swiftc \
  "$ROOT/Apollo/Radio/V2/RadioTuning.swift" \
  "$ROOT/Apollo/Radio/V2/RadioCandidate.swift" \
  "$ROOT/Apollo/Radio/V2/RadioPicker.swift" \
  "$ROOT/tests/Radio/RadioV2Checks.swift" \
  -o "$OUT"
"$OUT"
