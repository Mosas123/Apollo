#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/station-policy-checks"

swiftc \
  "$ROOT/Apollo/Catalog/MusicBrainz/MusicBrainzTagPolicy.swift" \
  "$ROOT/tests/Radio/StationPolicyChecks.swift" \
  -o "$OUT"
"$OUT"

swiftc \
  "$ROOT/Apollo/Core/Metadata/MusicVersionPolicy.swift" \
  "$ROOT/tests/Metadata/MusicVersionPolicyChecks.swift" \
  -o "$OUT.version"
"$OUT.version"

bash "$ROOT/scripts/test-radio-v2.sh"

bash "$ROOT/scripts/test-radio-style.sh"

bash "$ROOT/scripts/test-brain.sh"

bash "$ROOT/scripts/test-audio-match.sh"
