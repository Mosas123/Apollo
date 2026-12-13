#!/usr/bin/env bash
# Explicit invocation only. No app archive, dependency updates or IPA.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# These production declarations are top-level and end at an unindented brace.
# Fail closed if a declaration is missing, duplicated or unterminated.
extract() {
  local file="$1" name="$2" output="$3" attribute="${4:-}"
  printf 'import Foundation\n' > "$output"
  if [[ -n "$attribute" ]]; then printf '%s\n' "$attribute" >> "$output"; fi
  awk -v name="$name" '
    $0 ~ ("^(final )?(actor|struct|enum|class) " name "([ <:{]|$)") {
      if (found++) exit 2
      active=1
    }
    active { print }
    active && $0 == "}" { active=0; closed++ }
    END { if (found != 1 || closed != 1 || active) exit 3 }
  ' "$file" >> "$output"
}
run() {
  local name="$1"; shift
  echo "=== $name ==="
  swiftc -swift-version 6 -strict-concurrency=complete "$@" -o "$work/$name"
  "$work/$name"
}
policy=Apollo/Audio/PlaybackIntentGuard.swift
for name in BudgetWait CacheFreshness InterruptionRecovery PrefetchOwnership QualityUpgrade QueuePosition RecoveryPermission; do
  run "$name" "$policy" "tests/Playback/${name}Checks.swift"
done
run AddonRecovery Apollo/Audio/AddonFailureRecovery.swift tests/Playback/AddonRecoveryChecks.swift
run AudioCarrierMatch Apollo/Core/Metadata/TextMatch.swift \
  ApolloTube/ApolloTube/Sync/ArtistCredits.swift tests/Metadata/AudioCarrierMatchChecks.swift
extract Apollo/Audio/PlaybackManager.swift SharedPlaybackResolution "$work/SharedPlaybackResolution.swift"
run SharedPlaybackResolution "$work/SharedPlaybackResolution.swift" tests/Playback/SharedPlaybackResolutionChecks.swift
for name in RendererAdmissionPolicy SeekWatchdogBudget; do
  extract Apollo/Audio/PlayerController/PlayerController.swift "$name" "$work/$name.swift"
done
run RendererAdmission "$work/RendererAdmissionPolicy.swift" tests/Playback/RendererAdmissionChecks.swift
run SeekWatchdogBudget "$work/SeekWatchdogBudget.swift" tests/Playback/SeekWatchdogBudgetChecks.swift
extract Apollo/Catalog/Spotify/SpotifyAudioResolver.swift SpotifySharedLookup "$work/SpotifySharedLookup.swift" '@MainActor'
extract Apollo/Catalog/Spotify/SpotifyAudioResolver.swift SpotifyCarrierCache "$work/SpotifyCarrierCache.swift"
run SpotifySharedLookup "$work/SpotifySharedLookup.swift" tests/Metadata/SpotifySharedLookupChecks.swift
run SpotifyCarrierCache "$work/SpotifyCarrierCache.swift" tests/Metadata/SpotifyCarrierCacheChecks.swift
for name in AddonResponseCache EclipseStreamGate EclipsePreparationPolicy MusicAddonClientError EclipseResolutionDiagnostic; do
  extract Apollo/Core/MusicAddons/MusicAddonClient.swift "$name" "$work/$name.swift"
done
run AddonResponseCache "$work/AddonResponseCache.swift" tests/MusicAddons/AddonResponseCacheChecks.swift
run EclipseStreamGate "$work/EclipseStreamGate.swift" "$work/EclipsePreparationPolicy.swift" \
  "$work/MusicAddonClientError.swift" "$work/EclipseResolutionDiagnostic.swift" \
  tests/MusicAddons/EclipseStreamGateChecks.swift
# Existing integrated regression entry point (ListeningTimeChecks is a helper).
run PlaybackGuard "$policy" Apollo/Playback/ListeningTimeAccumulator.swift \
  Apollo/Audio/PlayerController/ApoloFiniteAudioWatchdog.swift \
  Apollo/SponsorBlock/SponsorBlockSkipPolicy.swift \
  tests/Playback/PlaybackGuardChecks.swift tests/Playback/ListeningTimeChecks.swift
echo 'CONSOLIDATION_REGRESSIONS_PASS suites=17'
