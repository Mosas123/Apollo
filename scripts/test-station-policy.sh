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
  "$ROOT/Apollo/Services/RadioTuning.swift" \
  "$ROOT/Apollo/Radio/StationIntent.swift" \
  "$ROOT/Apollo/Radio/RadioArcPolicy.swift" \
  "$ROOT/tests/Radio/RadioArcPolicyChecks.swift" \
  -o "$OUT.arc"
"$OUT.arc"

swiftc \
  "$ROOT/Apollo/Radio/RadioFeedback.swift" \
  "$ROOT/tests/Radio/RadioFeedbackChecks.swift" \
  -o "$OUT.feedback"
"$OUT.feedback"

swiftc \
  "$ROOT/Apollo/Radio/RadioRefillPolicy.swift" \
  "$ROOT/tests/Radio/RadioRefillPolicyChecks.swift" \
  -o "$OUT.refill"
"$OUT.refill"

swiftc \
  "$ROOT/Apollo/Radio/RadioMood.swift" \
  "$ROOT/tests/Radio/RadioMoodChecks.swift" \
  -o "$OUT.mood"
"$OUT.mood"

swiftc \
  "$ROOT/Apollo/Radio/RadioMood.swift" \
  "$ROOT/Apollo/Radio/StationIntent.swift" \
  "$ROOT/Apollo/Radio/RadioLeadInPolicy.swift" \
  "$ROOT/tests/Radio/RadioLeadInPolicyChecks.swift" \
  -o "$OUT.lead"
"$OUT.lead"

swiftc \
  "$ROOT/Apollo/Services/RadioTuning.swift" \
  "$ROOT/Apollo/Radio/RadioWavePolicy.swift" \
  "$ROOT/Apollo/Radio/RadioFatiguePolicy.swift" \
  "$ROOT/tests/Radio/RadioLongSessionChecks.swift" \
  -o "$OUT.long"
"$OUT.long"

swiftc \
  "$ROOT/Apollo/Radio/RadioRefillPolicy.swift" \
  "$ROOT/Apollo/Radio/RadioWavePolicy.swift" \
  "$ROOT/Apollo/Radio/RadioFatiguePolicy.swift" \
  "$ROOT/Apollo/Radio/RadioFeedback.swift" \
  "$ROOT/tests/Radio/RadioSessionSimulationChecks.swift" \
  -o "$OUT.simulation"
"$OUT.simulation"
