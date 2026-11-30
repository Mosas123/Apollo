#!/usr/bin/env bash
# A playable carrier must share a performer with the catalogue track.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/audio-carrier-match-checks"

swiftc \
  "$ROOT/Apollo/Core/Metadata/TextMatch.swift" \
  "$ROOT/ApolloTube/ApolloTube/Sync/ArtistCredits.swift" \
  "$ROOT/tests/Metadata/AudioCarrierMatchChecks.swift" \
  -o "$OUT"
"$OUT"
