#!/usr/bin/env bash
# The audio style model's pure parts: mel front end (against the reference
# fixture), resampling and Discogs style mapping. No model, no network.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/radio-style-checks"

swiftc \
  "$ROOT/Apollo/Radio/RadioGenreFamily.swift" \
  "$ROOT/Apollo/Radio/RadioSubgenre.swift" \
  "$ROOT/Apollo/Radio/RadioStyleFrontEnd.swift" \
  "$ROOT/Apollo/Radio/RadioStylePolicy.swift" \
  "$ROOT/Apollo/Radio/RadioSoundPolicy.swift" \
  "$ROOT/Apollo/Radio/RadioStreamResampler.swift" \
  "$ROOT/tests/Radio/RadioStyleFixture.swift" \
  "$ROOT/tests/Radio/RadioStyleChecks.swift" \
  -o "$OUT"
"$OUT"
