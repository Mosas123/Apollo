#!/usr/bin/env bash
# Song-transition metric and policies (Apollo/Audio/TransitionGap.swift),
# replayed with device timelines. See docs/SONG_TRANSITIONS_PLAN.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/transition-gap-checks"

swiftc -swift-version 6 -strict-concurrency=complete -parse-as-library \
  "$ROOT/Apollo/Audio/TransitionGap.swift" \
  "$ROOT/tests/Playback/TransitionGapChecks.swift" \
  -o "$OUT"
"$OUT"
