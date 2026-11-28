#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/addon-manifest-checks"

swiftc \
  "$ROOT/Apollo/Core/MusicAddons/MusicAddonRegistry.swift" \
  "$ROOT/Apollo/Core/MusicAddons/MusicAddonManifest.swift" \
  "$ROOT/tests/Addons/MusicAddonManifestChecks.swift" \
  -o "$OUT"
"$OUT"
