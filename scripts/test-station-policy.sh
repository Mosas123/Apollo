#!/usr/bin/env bash
# SCRATCH: run every check touched by the combined QA build.
set -euo pipefail
cd "$(dirname "$0")/.."
echo "== proxy"; bash scripts/test-local-audio-proxy.sh
echo "== route change + call resume"
swiftc Apollo/Audio/PlayerController/AudioRouteChangePolicy.swift tests/Playback/AudioRouteChangeChecks.swift -o /tmp/route-checks
/tmp/route-checks
echo "== transition gap"; bash scripts/test-transition-gap.sh
echo "== log session"; bash scripts/test-apollo-log-session.sh
echo "== addon quality"; bash scripts/test-addon-quality-policy.sh
echo "== sponsorblock"; bash scripts/test-sponsorblock-source-scope.sh
echo "== radio v2"; bash scripts/test-radio-v2.sh
echo "== radio style"; bash scripts/test-radio-style.sh
echo "== station policy"; bash scripts/test-station-policy.orig.sh
