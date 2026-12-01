#!/usr/bin/env bash
# Pure Apollo Brain policies.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/brain-checks"

swiftc \
  "$ROOT/Apollo/Brain/SecretTapCounter.swift" \
  "$ROOT/Apollo/Brain/BrainSignal.swift" \
  "$ROOT/Apollo/Brain/ListenerModel.swift" \
  "$ROOT/Apollo/Brain/BrainDiagnostics.swift" \
  "$ROOT/Apollo/Brain/BrainFatigue.swift" \
  "$ROOT/Apollo/Brain/BrainBlocks.swift" \
  "$ROOT/tests/Brain/BrainChecks.swift" \
  -o "$OUT"
"$OUT"
