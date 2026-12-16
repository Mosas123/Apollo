#!/usr/bin/env bash
set -euo pipefail
repo="$(git rev-parse --show-toplevel)"
lab="$repo/scripts/deezer-d3-routing/pm01"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
git -C "$repo" show 623bbe0ce4a733926cf10ccc0bd16922cbe9867b:Apollo/Core/Metadata/TextMatch.swift > "$tmp/TextMatch.swift"
swiftc -swift-version 6 -warnings-as-errors -O -parse-as-library \
  "$tmp/TextMatch.swift" "$lab/SuppliedFormula.swift" "$lab/EvidencePrototype.swift" "$lab/ContextualPrototype.swift" "$lab/PMContextualChecks.swift" "$lab/PM01RealReplay.swift" -o "$tmp/pm01-real"
"$tmp/pm01-real" "$lab/real-corpus.json" "$lab/recording-attestations.json"
swiftc -swift-version 6 -warnings-as-errors -O -parse-as-library \
  "$tmp/TextMatch.swift" "$lab/SuppliedFormula.swift" "$lab/EvidencePrototype.swift" "$lab/ContextualPrototype.swift" "$lab/PM01PublicHoldout.swift" -o "$tmp/pm01-public"
"$tmp/pm01-public" "$lab/public-holdout.json"
