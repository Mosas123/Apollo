#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/download-policy-checks"

swiftc \
  "$ROOT/Apollo/Services/LocalAudioFilePolicy.swift" \
  "$ROOT/tests/Downloads/LocalAudioFilePolicyChecks.swift" \
  -o "$OUT"
"$OUT"
