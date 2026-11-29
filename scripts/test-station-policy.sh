#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/station-policy-checks"

swiftc \
  "$ROOT/Apollo/Radio/StationDiversityPolicy.swift" \
  "$ROOT/Apollo/Catalog/MusicBrainz/MusicBrainzTagPolicy.swift" \
  "$ROOT/tests/Radio/StationPolicyChecks.swift" \
  -o "$OUT"
"$OUT"

swiftc \
  "$ROOT/Apollo/Core/Metadata/MusicVersionPolicy.swift" \
  "$ROOT/tests/Metadata/MusicVersionPolicyChecks.swift" \
  -o "$OUT.version"
"$OUT.version"

swiftc \
  "$ROOT/Apollo/Core/Metadata/MusicVersionPolicy.swift" \
  "$ROOT/tests/Metadata/MusicVersionPolicyChecks.swift" \
  -o "$OUT.version"
"$OUT.version"
