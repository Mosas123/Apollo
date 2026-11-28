#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/podcast-rss-checks"

swiftc \
  "$ROOT/Apollo/Core/Podcast/PodcastRSSFeed.swift" \
  "$ROOT/tests/Podcast/PodcastRSSParserChecks.swift" \
  -o "$OUT"
"$OUT"
