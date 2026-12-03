#!/usr/bin/env bash
# Controlled transport checks for Apollo/Audio/LocalAudioProxy.swift (real
# proxy code, loopback test upstream). See docs/LOCAL_AUDIO_PROXY_INVESTIGATION.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/local-audio-proxy-checks"

swiftc -swift-version 6 -strict-concurrency=complete -parse-as-library -D APOLLO_PROXY_TESTING \
  "$ROOT/Apollo/Audio/LocalAudioProxy.swift" \
  "$ROOT/tests/Playback/LocalAudioProxyTestSupport.swift" \
  "$ROOT/tests/Playback/LocalAudioProxyTransportChecks.swift" \
  -o "$OUT"
"$OUT"
