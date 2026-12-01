#!/usr/bin/env bash
# Pure radio v2 policies: picker, artist rule, ring mix, vibe and buffer.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/radio-v2-checks"

swiftc \
  "$ROOT/Apollo/Radio/RadioTuning.swift" \
  "$ROOT/Apollo/Radio/RadioCandidate.swift" \
  "$ROOT/Apollo/Radio/RadioPicker.swift" \
  "$ROOT/Apollo/Radio/RadioFeedback.swift" \
  "$ROOT/Apollo/Radio/RadioEnergy.swift" \
  "$ROOT/Apollo/Radio/RadioGenre.swift" \
  "$ROOT/Apollo/Radio/RadioGenreFamily.swift" \
  "$ROOT/Apollo/Radio/RadioSubgenre.swift" \
  "$ROOT/Apollo/Radio/RadioLongSession.swift" \
  "$ROOT/Apollo/Radio/RadioLanguage.swift" \
  "$ROOT/Apollo/Radio/RadioMemory.swift" \
  "$ROOT/Apollo/Radio/RadioSeeds.swift" \
  "$ROOT/Apollo/Radio/RadioDiagnostics.swift" \
  "$ROOT/Apollo/Radio/RadioBrainPlan.swift" \
  "$ROOT/Apollo/Brain/BrainSignal.swift" \
  "$ROOT/Apollo/Brain/ListenerModel.swift" \
  "$ROOT/Apollo/Brain/BrainFatigue.swift" \
  "$ROOT/Apollo/Brain/BrainRecommend.swift" \
  "$ROOT/Apollo/Radio/RadioFrontier.swift" \
  "$ROOT/tests/Radio/RadioV2Checks.swift" \
  -o "$OUT"
"$OUT"
