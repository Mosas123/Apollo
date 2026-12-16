#!/usr/bin/env bash
set -euo pipefail
baseline=623bbe0ce4a733926cf10ccc0bd16922cbe9867b
repo="$(git rev-parse --show-toplevel)"
lab="$repo/scripts/deezer-d3-routing/pm01"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/base"
cd "$repo"
git archive "$baseline" \
  Apollo/Core/Metadata/TextMatch.swift \
  Apollo/Core/Metadata/MusicVersionPolicy.swift \
  Apollo/Core/Metadata/MusicRecordingSelectionPolicy.swift \
  Apollo/Catalog/CatalogueCarrierMatching.swift \
  Apollo/Catalog/Deezer/DeezerPlaybackBoundary.swift \
  Apollo/Catalog/Deezer/DeezerCarrierHandoff.swift \
  Apollo/Core/MusicSources/MusicCatalog.swift \
  ApolloTube/ApolloTube/Streaming/PlaybackResult.swift \
  Apollo/Networking/Models/YTItem.swift \
  Apollo/Search/SearchParser.swift \
  scripts/deezer-d2-ui/extract_models.py | tar -x -C "$tmp/base"
cd "$tmp/base"
RUNNER_TEMP="$tmp" python3 scripts/deezer-d2-ui/extract_models.py
swiftc -swift-version 6 -warnings-as-errors -O -parse-as-library \
  Apollo/Core/Metadata/TextMatch.swift \
  Apollo/Core/Metadata/MusicVersionPolicy.swift \
  Apollo/Core/Metadata/MusicRecordingSelectionPolicy.swift \
  Apollo/Catalog/CatalogueCarrierMatching.swift \
  Apollo/Catalog/Deezer/DeezerPlaybackBoundary.swift \
  Apollo/Catalog/Deezer/DeezerCarrierHandoff.swift \
  Apollo/Core/MusicSources/MusicCatalog.swift \
  ApolloTube/ApolloTube/Streaming/PlaybackResult.swift \
  "$tmp/CatalogueUIModelDeclarations.swift" \
  "$lab/SuppliedFormula.swift" "$lab/EvidencePrototype.swift" "$lab/PM01MatchingLab.swift" \
  -o "$tmp/pm01"
"$tmp/pm01" "$lab/corpus.json"
