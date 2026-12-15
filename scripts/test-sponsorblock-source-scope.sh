#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp_dir="$(mktemp -d)"
trap 'rm -rf "$temp_dir"' EXIT
swiftc -swift-version 6 -strict-concurrency=complete \
  Apollo/SponsorBlock/SponsorBlockSkipPolicy.swift \
  tests/SponsorBlock/SponsorBlockSourceScopeChecks.swift \
  -o "$temp_dir/sponsorblock-source-checks"
"$temp_dir/sponsorblock-source-checks"

# Never regress the actual call sites: matching a videoId and stream URL
# does NOT certify the source as YouTube. Both gate and intro bypass matter.
python3 - <<'PY'
from pathlib import Path
integration=Path("Apollo/SponsorBlock/SponsorBlockIntegration.swift").read_text()
manager=Path("Apollo/Audio/PlaybackManager.swift").read_text()
policy=Path("Apollo/SponsorBlock/SponsorBlockSkipPolicy.swift").read_text()
assert "SponsorBlockSkipPolicy.allowsSource(clientName: source.clientName)" in integration
# Canonical catalogue IDs and third-party streams must both bypass YouTube
# intro timestamps; retain the original source, identity and episode guards.
assert "let canonical = DeezerPlaybackBoundary.trackID(videoId) != nil" in manager
bypass = manager.split("bypassSponsorBlock: ", 1)[1].split(",\n", 1)[0]
assert "".join(bypass.split()) == (
    "canonical||externalSource"
    "||!SponsorBlockSkipPolicy.allowsSource(clientName:audioResult.clientName)"
    "||audioResult.videoId!=videoId"
    "||queueSong?.contentKind==.episode"
    "||queueSong?.contentKind==.podcast"
), "SponsorBlock intro bypass lost a provenance guard"
assert "source.streamUrl == nowPlaying.currentStreamURL" in integration
assert "source.videoId == id" in integration
assert '"addon"' not in policy.split("static func allowsSource")[1].split("default:")[0]
print("SponsorBlock call-site provenance protections passed")
PY
