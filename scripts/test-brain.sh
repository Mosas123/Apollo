#!/usr/bin/env bash
# Pure Apollo Brain policies.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/brain-checks"

swiftc \
  "$ROOT/Apollo/Brain/SecretTapCounter.swift" \
  "$ROOT/Apollo/Brain/BrainSignal.swift" \
  "$ROOT/tests/Brain/BrainChecks.swift" \
  -o "$OUT"
"$OUT"
