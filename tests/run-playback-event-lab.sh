#!/usr/bin/env bash
# S9.3.1: standalone experiment. No app build or IPA.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
phase="${1:-all}"
case "$phase" in
  all|persistence|matching|queue|addons|artwork) ;;
  *) echo "Unknown regression phase: $phase" >&2; exit 2 ;;
esac
if [[ "$phase" == all || "$phase" == persistence ]]; then
swift --version
for name in PlaybackEventCancellationBaseline PlaybackEventPersistenceA1; do
  swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
    "$root/tests/Playback/$name.swift" -o "$work/$name"
  "$work/$name"
done
mkdir -p "$work/grdb/Sources/EventLab"
cp "$root/tests/Playback/PlaybackEventGRDBChecks.swift" "$work/grdb/Sources/EventLab/main.swift"
# Use the same GRDB revision as Apollo's checked-in Package.resolved.
cat > "$work/grdb/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "PlaybackEventLab",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", revision: "92a554cd0d5e8d67cb18993c6054e73fe42c066c")
    ],
    targets: [
        .executableTarget(name: "EventLab", dependencies: [
            .product(name: "GRDB", package: "GRDB.swift")
        ], swiftSettings: [.unsafeFlags(["-parse-as-library"])])
    ]
)
SWIFT
swift run --package-path "$work/grdb" EventLab
# Compile the actual production store, excluding only the unrelated UI recorder.
src="$work/grdb/Sources/EventLab"
rm "$src/main.swift"
awk '/^@MainActor$/ { exit } { print }' "$root/Apollo/Playback/PlaybackEventStore.swift" > "$src/PlaybackEventStore.swift"
grep -q '^actor PlaybackEventStore {' "$src/PlaybackEventStore.swift"
cp "$root/Apollo/Playback/PlaybackEvent.swift" "$src/"
cp "$root/Apollo/Playback/PlaybackEventPolicy.swift" "$src/"
cp "$root/Apollo/Database/Entities/PlaybackEventEntity.swift" "$src/"
cp "$root/Apollo/Database/DatabaseMigrations.swift" "$src/"
cp "$root/Apollo/Database/DatabaseSchema.swift" "$src/"
cp "$root/tests/Playback/PlaybackEventProductionChecks.swift" "$src/main.swift"
swift run --package-path "$work/grdb" EventLab
echo 'PLAYBACK_EVENT_LAB_PASS suites=4'
  echo 'S93_PHASE_PASS persistence'
fi

if [[ "$phase" == all || "$phase" == matching ]]; then
# S9.3.2 B0: actual recording policy, synthetic fixtures only.
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$root/Apollo/Core/Metadata/MusicRecordingSelectionPolicy.swift" \
  "$root/Apollo/Core/Metadata/TextMatch.swift" \
  "$root/ApolloTube/ApolloTube/Sync/ArtistCredits.swift" \
  "$root/tests/Metadata/AlbumRecordingRejectionBaseline.swift" \
  -o "$work/AlbumRecordingRejectionBaseline"
"$work/AlbumRecordingRejectionBaseline"
# S9.3.2 A1: experimental collaborative credit recovery.
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$root/Apollo/Core/Metadata/MusicRecordingSelectionPolicy.swift" \
  "$root/Apollo/Core/Metadata/TextMatch.swift" \
  "$root/ApolloTube/ApolloTube/Sync/ArtistCredits.swift" \
  "$root/tests/Metadata/AlbumCollaborativeMatchingA1.swift" \
  -o "$work/AlbumCollaborativeMatchingA1"
"$work/AlbumCollaborativeMatchingA1"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$root/Apollo/Core/Metadata/MusicRecordingSelectionPolicy.swift" \
  "$root/Apollo/Core/Metadata/TextMatch.swift" \
  "$root/ApolloTube/ApolloTube/Sync/ArtistCredits.swift" \
  "$root/tests/Metadata/AlbumCollaborativeMatchingA2.swift" \
  -o "$work/AlbumCollaborativeMatchingA2"
"$work/AlbumCollaborativeMatchingA2"
# S9.3.2.18: compile the exact production diagnostic method in isolation.
{
  printf 'import Foundation\nenum SearchParser {\n'
  sed -n '/^    static func creditAuditSummary(from json:/,/^    }$/p' "$root/Apollo/Search/SearchParser.swift"
  printf '}\n'
} > "$work/SearchCreditAuditExtract.swift"
grep -q 'static func creditAuditSummary' "$work/SearchCreditAuditExtract.swift"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$root/ApolloTube/ApolloTube/Sync/ArtistCredits.swift" \
  "$work/SearchCreditAuditExtract.swift" \
  "$root/tests/Metadata/SearchCreditAuditChecks.swift" \
  -o "$work/SearchCreditAuditChecks"
"$work/SearchCreditAuditChecks"
# Current catalogue matching is covered by the Deezer carrier/boundary labs
# in M6; retired resolver/fallback suites no longer exist in the repository.
  echo 'S93_PHASE_PASS matching'
fi

if [[ "$phase" == all || "$phase" == queue ]]; then
# S9.3.4.3: existing production queue ownership and permission policies.
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$root/Apollo/Audio/PlaybackIntentGuard.swift" \
  "$root/tests/Playback/QueueRecoveryBaselineChecks.swift" \
  -o "$work/QueueRecoveryBaselineChecks"
"$work/QueueRecoveryBaselineChecks"
# S9.3.4.6: extract the actual explicit retry method, with a minimal queue fixture.
{
  printf 'import Foundation\nfinal class QueueRetryExtract {\n'
  printf '    var failedCatalogueSelection: (generation: Int, id: String)?\n    var isResolvingNext = false\n    var queueSongs: [QueueRow] = []\n    var queueIndex = 0\n    var playbackGeneration = 0\n    var retries = 0\n    func playCurrentSong(logContext: String) { retries += 1 }\n'
  sed -n '/^    var hasFailedCatalogueSelection: Bool {/,/^    }$/p' "$root/Apollo/Audio/NowPlaying.swift"
  sed -n '/^    func retryUnresolvedCatalogueSelection()/,/^    }$/p' "$root/Apollo/Audio/NowPlaying.swift"
  printf '}\n'
} > "$work/QueueRetryExtract.swift"
grep -q 'func retryUnresolvedCatalogueSelection' "$work/QueueRetryExtract.swift"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$root/Apollo/Audio/PlaybackIntentGuard.swift" \
  "$root/Apollo/Catalog/CatalogueCarrierMatching.swift" \
  "$root/Apollo/Catalog/Deezer/DeezerPlaybackBoundary.swift" \
  "$root/Apollo/Core/MusicSources/MusicCatalog.swift" \
  "$root/Apollo/Core/Metadata/TextMatch.swift" \
  "$root/Apollo/Core/Metadata/MusicVersionPolicy.swift" \
  "$work/QueueRetryExtract.swift" \
  "$root/tests/Playback/QueueCatalogueRetryChecks.swift" \
  -o "$work/QueueCatalogueRetryChecks"
"$work/QueueCatalogueRetryChecks"
{
  printf 'import Foundation\n'
  sed -n '/^struct PlaybackMetadataSnapshot: Sendable {/,/^}$/p' "$root/Apollo/Audio/NowPlaying.swift"
  printf 'final class TerminalMetadataExtract {\n var videoId: String?\n var title = ""\n var artist = ""\n var albumTitle = ""\n var artists: [Artist] = []\n var confirmedMetadata: (videoId: String, value: Resolved)?\n var publishedArtwork: (videoId: String, url: String)?\n var queueSongs: [Row] = []\n var queueIndex = 0\n var hasFailedCatalogueSelection = false\n'
  sed -n '/^    var currentMetadata: PlaybackMetadataSnapshot? {/,/^    }$/p; /^    func metadataSnapshot(for videoId:/,/^    }$/p; /^    var displayTitle:/p; /^    var displayAlbumTitle:/p; /^    var displayArtist: String {/,/^    }$/p' "$root/Apollo/Audio/NowPlaying.swift"
  printf '}\n'
} > "$work/TerminalMetadataExtract.swift"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$work/TerminalMetadataExtract.swift" \
  "$root/tests/Playback/QueueTerminalMetadataChecks.swift" \
  -o "$work/QueueTerminalMetadataChecks"
"$work/QueueTerminalMetadataChecks"
# S9.3.5.2: reuse historical regression suites without changing their cases.
bash "$root/scripts/test-sponsorblock-source-scope.sh"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$root/Apollo/Audio/PlaybackIntentGuard.swift" \
  "$root/Apollo/Playback/ListeningTimeAccumulator.swift" \
  "$root/Apollo/Audio/PlayerController/ApoloFiniteAudioWatchdog.swift" \
  "$root/Apollo/SponsorBlock/SponsorBlockSkipPolicy.swift" \
  "$root/tests/Playback/PlaybackGuardChecks.swift" \
  "$root/tests/Playback/ListeningTimeChecks.swift" \
  -o "$work/HistoricalPlaybackGuardChecks"
"$work/HistoricalPlaybackGuardChecks"
echo 'S93_HISTORICAL_EOF_REGRESSION_PASS suites=2'
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$root/Apollo/Audio/PlaybackIntentGuard.swift" \
  "$root/tests/Playback/TerminalClockEvidenceChecks.swift" \
  -o "$work/TerminalClockEvidenceChecks"
"$work/TerminalClockEvidenceChecks"
  echo 'S93_PHASE_PASS queue'
fi

if [[ "$phase" == all || "$phase" == addons ]]; then
{
  printf 'import Foundation\n'
  sed -n '/^enum EclipseRecordingIdentity {/,/^}$/p' "$root/Apollo/Core/MusicAddons/MusicAddonClient.swift"
} > "$work/EclipseRecordingIdentity.swift"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$work/EclipseRecordingIdentity.swift" \
  "$root/tests/Playback/EclipseRecordingIdentityChecks.swift" \
  -o "$work/EclipseRecordingIdentityChecks"
"$work/EclipseRecordingIdentityChecks"
{
  printf 'import Foundation\n'
  sed -n '/^enum AddonStreamQuality: String, Sendable {/,/^}$/p; /^struct AddonStream: Sendable {/,/^}$/p' "$root/Apollo/Core/MusicAddons/MusicAddonClient.swift"
} > "$work/EclipseAACStreamExtract.swift"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$work/EclipseAACStreamExtract.swift" \
  "$root/Apollo/Core/MusicAddons/AddonStreamQualityPolicy.swift" \
  "$root/tests/Playback/EclipseAACQualityChecks.swift" \
  -o "$work/EclipseAACQualityChecks"
"$work/EclipseAACQualityChecks"
# Exercise real per-installation resolver methods with deterministic provider fixtures.
{
  printf 'import Foundation\nenum ResolverFlowExtract {\n'
  sed -n '/^    struct Match: Sendable {/,/^    }$/p; /^    private static func cacheKey(/,/^    }$/p; /^    private struct Criteria: Sendable {/,/^    }$/p; /^    private static func canonicalRejection(/,/^    }$/p; /^    private static func matchesEditionHint(/,/^    }$/p; /^    private static func candidateRejection(/,/^    }$/p; /^    private static func acceptsRecoveryStream(/,/^    }$/p; /^    private static func verified(/,/^    }$/p; /^    private static func bestLossyMatch(/,/^    }$/p; /^    private static func resolveLossy(/,/^    }$/p; /^    private static func verifyLossyMatch(/,/^    }$/p; /^    private static func bestMatch(/,/^    }$/p; /^    private static func corroboratedLookupCandidate(/,/^    }$/p; /^    private static func candidates(/,/^    }$/p; /^    private static func filterAlbumTracks(/,/^    }$/p; /^    private static func albumKey(/,/^    }$/p; /^    private static func resolveBest</,/^    }$/p; /^    private static func dedupe(/,/^    }$/p; /^    private static func positiveISRC(/,/^    }$/p; /^    private static func recordingKey(/,/^    }$/p; /^    private static func editionPriority(/,/^    }$/p; /^    private static func score(/,/^    }$/p' "$root/Apollo/Core/MusicAddons/AddonSourceResolver.swift"
  cat <<'SWIFT'
    private static func albumCandidates(in client: MusicAddonClient, installationKey: String, criteria: Criteria, preferAtmos: Bool, preferHiRes: Bool) async -> [AddonTrack] { [] }
    static func testCacheKey(isrc: String?, requireCD: Bool, preferAtmos: Bool, preferHiRes: Bool) -> String {
        cacheKey(title: "Example Song", artist: "Example Artist", album: nil, duration: 180,
                 isrc: isrc, requireCD: requireCD, preferAtmos: preferAtmos, preferHiRes: preferHiRes)
    }
    static func run(installation: MusicAddonInstallation, lossy: Bool, isrc: String?, verifyURL: @escaping @Sendable (URL) async -> URL? = { $0 }) async -> Match? {
        let criteria = Criteria(title: "Example Song", artist: "Example Artist", album: nil, duration: 180, isExplicit: false, isrc: isrc, queries: ["Example Artist Example Song"], canonicalArtists: nil, canonicalID: nil)
        if lossy { return await bestLossyMatch(in: installation, criteria: criteria, priority: .normal, verifyURL: verifyURL) }
        return await bestMatch(in: installation, criteria: criteria, requireCD: false, preferAtmos: false, preferHiRes: false, priority: .normal)?.0
    }
}
SWIFT
  sed -n '/^struct AddonTrack: Sendable, Equatable {/,/^}$/p' "$root/Apollo/Core/MusicAddons/MusicAddonClient.swift"
  sed -n '/^enum CatalogueRecoveryContext {/,/^}$/p' "$root/Apollo/Audio/PlaybackManager.swift"
} > "$work/ResolverFlowExtract.swift"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$work/ResolverFlowExtract.swift" \
  "$work/EclipseRecordingIdentity.swift" \
  "$work/EclipseAACStreamExtract.swift" \
  "$root/Apollo/Core/MusicAddons/AddonStreamQualityPolicy.swift" \
  "$root/Apollo/Core/Metadata/TextMatch.swift" \
  "$root/Apollo/Core/Metadata/MusicVersionPolicy.swift" \
  "$root/tests/Playback/EclipseResolverFlowChecks.swift" \
  -o "$work/EclipseResolverFlowChecks"
"$work/EclipseResolverFlowChecks"
{
  printf 'import Foundation\nenum AddonSourceResolver {\n'
  sed -n '/^    struct Match: Sendable {/,/^    }$/p' "$root/Apollo/Core/MusicAddons/AddonSourceResolver.swift"
  printf '}\n'
  sed -n '/^actor AddonMatchCache {/,/^}$/p' "$root/Apollo/Core/MusicAddons/AddonSourceResolver.swift"
  sed -n '/^struct AddonTrack: Sendable, Equatable {/,/^}$/p' "$root/Apollo/Core/MusicAddons/MusicAddonClient.swift"
} > "$work/EclipseMatchCacheExtract.swift"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$work/EclipseMatchCacheExtract.swift" \
  "$work/EclipseAACStreamExtract.swift" \
  "$root/tests/Playback/EclipseMatchCacheChecks.swift" \
  -o "$work/EclipseMatchCacheChecks"
"$work/EclipseMatchCacheChecks"
# Reuse the historical independent Hi-Res / Dolby policy suite.
bash "$root/scripts/test-addon-quality-policy.sh"
echo 'ECLIPSE_HISTORICAL_QUALITY_PASS suites=1'
{
  printf 'import Foundation\n'
  sed -n '/^struct MusicAddonInstallation: Sendable, Codable, Equatable {/,/^}$/p' "$root/Apollo/Core/MusicAddons/MusicAddonRegistry.swift"
  sed -n '/^actor AddonResponseCache {/,/^}$/p; /^struct AddonTrack: Sendable, Equatable {/,/^}$/p' "$root/Apollo/Core/MusicAddons/MusicAddonClient.swift"
  sed -n '/^actor AddonAlbumCache {/,/^}$/p' "$root/Apollo/Core/MusicAddons/AddonSourceResolver.swift"
} > "$work/EclipseConfigurationCacheExtract.swift"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$work/EclipseConfigurationCacheExtract.swift" \
  "$root/tests/Playback/EclipseConfigurationCacheChecks.swift" \
  -o "$work/EclipseConfigurationCacheChecks"
"$work/EclipseConfigurationCacheChecks"
# Guard the production ownership checks at both direct resolution boundaries.
resolver="$root/Apollo/Audio/PlaybackManager.swift"
store="$root/Apollo/Core/MusicAddons/MusicAddonsStore.swift"
test "$(grep -Fc 'try await validateAddonConfiguration(installation)' "$resolver")" -eq 2
grep -Fq 'guard current == installation else { throw CancellationError() }' "$resolver"
grep -Fq 'guard revision == configurationRevision,' "$store"
grep -Fq 'registry.installations.first(where: { $0.key == key }) == previous' "$store"
echo 'ECLIPSE_CONFIGURATION_OWNERSHIP_STATIC_PASS'
# Upper playback cache must not retain addon URLs without immutable provenance.
grep -Fq 'guard !Task.isCancelled, result.clientName != "addon" || result.addonConfigurationRevision != nil else { return }' "$root/Apollo/Audio/PlaybackManager.swift"
grep -Fq 'inflightLosslessRevisions[videoId] == revision' "$root/Apollo/Audio/PlaybackManager.swift"
grep -Fq 'inflightLossyRevisions[videoId] == revision' "$root/Apollo/Audio/PlaybackManager.swift"
test "$(grep -Fc 'return stillRegistered && revision == currentRevision && !Task.isCancelled ? result : nil' "$root/Apollo/Audio/PlaybackManager.swift")" -eq 2
echo 'ECLIPSE_UPPER_CACHE_OWNERSHIP_STATIC_PASS'
{
  printf 'import Foundation\n'
  sed -n '/^struct RecentCataloguePlayback {/,/^}$/p' "$root/Apollo/Audio/PlaybackManager.swift"
  printf 'actor UpperCacheExtract {\n'
  printf '    private var recentCatalogue = RecentCataloguePlayback()\n'
  printf '    private var upgradeResultCache: [String: (result: PlaybackResult, at: Date, metadataKey: String?)] = [:]\n'
  sed -n '/^    private func currentUpgradeEntry(/,/^    }$/p; /^    private func cacheUpgradeResult(/,/^    }$/p; /^    private func catalogueMetadataKey(/,/^    }$/p' "$root/Apollo/Audio/PlaybackManager.swift"
  cat <<'SWIFT'
    private var selected: SongItem?
    func select(_ song: SongItem?) { selected = song }
    private func enrichedLookupSong(for videoId: String) async -> SongItem? {
        guard selected?.videoId == videoId else { return nil }
        return selected
    }
    func put(_ result: PlaybackResult, id: String, song: SongItem? = nil) {
        cacheUpgradeResult(result, for: id, song: song)
    }
    func read(id: String) async -> PlaybackResult? { await currentUpgradeEntry(videoId: id)?.result }
}
SWIFT
} > "$work/UpperCacheExtract.swift"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$root/Apollo/Catalog/CatalogueCarrierMatching.swift" \
  "$root/Apollo/Catalog/Deezer/DeezerPlaybackBoundary.swift" \
  "$root/Apollo/Core/MusicSources/MusicCatalog.swift" \
  "$root/Apollo/Core/Metadata/TextMatch.swift" \
  "$root/Apollo/Core/Metadata/MusicVersionPolicy.swift" \
  "$work/UpperCacheExtract.swift" \
  "$root/ApolloTube/ApolloTube/Streaming/PlaybackResult.swift" \
  "$root/tests/Playback/EclipseUpperCacheChecks.swift" \
  -o "$work/EclipseUpperCacheChecks"
"$work/EclipseUpperCacheChecks"
# Final dispatch must recheck addon ownership after buffering.
grep -Fq 'guard await isCurrentAddonResult(audioResult) else { throw CancellationError() }' "$root/Apollo/Audio/PlaybackManager.swift"
grep -Fq 'guard await isCurrentAddonResult(result), await isCurrentIntent(intentGeneration) else { return false }' "$root/Apollo/Audio/PlaybackManager.swift"
test "$(grep -Fc 'addonConfigurationRevision: installation.runtimeConfigurationRevision' "$root/Apollo/Audio/PlaybackManager.swift")" -eq 2
echo 'ECLIPSE_FINAL_DISPATCH_STATIC_PASS'
  echo 'S93_PHASE_PASS addons'
fi

if [[ "$phase" == all || "$phase" == artwork ]]; then
# Reuse the production artwork policy; only add the podcast-specific regression.
sed -n '/^enum MusicArtworkSelectionPolicy {/,/^}$/p' "$root/Apollo/Core/Metadata/MusicRecordingSelectionPolicy.swift" > "$work/PodcastArtworkPolicy.swift"
cat > "$work/PodcastArtworkChecks.swift" <<'SWIFT'
import Foundation
@main struct PodcastArtworkChecks {
    static func main() {
        let cases: [(String?, Bool)] = [
            (nil, true), ("", true), ("  ", true),
            ("https://i.ytimg.com/vi/abc/hqdefault.jpg", true),
            ("https://is1-ssl.mzstatic.com/episode.jpg", false),
            ("https://i.scdn.co/image/episode", false),
            ("https://cdn.example.org/show.jpg", false)
        ]
        for (url, expected) in cases {
            precondition(MusicArtworkSelectionPolicy.needsPodcastShowArtwork(url) == expected)
        }
        print("PODCAST_ARTWORK_POLICY_PASS cases=\(cases.count)")
    }
}
SWIFT
# Extract only the two relevant methods, not unrelated music matching dependencies.
{
  printf 'import Foundation\nenum MusicArtworkSelectionPolicy {\n'
  sed -n '/^    static func needsPodcastShowArtwork(/,/^    }$/p; /^    static func isVideoThumbnail(/,/^    }$/p' "$work/PodcastArtworkPolicy.swift"
  printf '}\n'
} > "$work/PodcastArtworkExtract.swift"
swiftc -parse-as-library -swift-version 6 "$work/PodcastArtworkExtract.swift" "$work/PodcastArtworkChecks.swift" -o "$work/PodcastArtworkChecks"
"$work/PodcastArtworkChecks"
grep -Fq 'guard MusicArtworkSelectionPolicy.needsPodcastShowArtwork(thumb) else { return }' "$root/Apollo/Audio/NowPlaying.swift"
# Reuse historical PR artwork/matching suite, without counting overlapping cases twice.
swiftc -parse-as-library \
  "$root/Apollo/Core/Metadata/TextMatch.swift" \
  "$root/Apollo/Core/Metadata/MusicRecordingSelectionPolicy.swift" \
  "$root/tests/Playback/StudioAudioMatchChecks.swift" \
  -o "$work/StudioAudioMatchChecks"
"$work/StudioAudioMatchChecks"
echo 'ARTWORK_HISTORICAL_POLICY_PASS suites=1'
# The latest CDN request owns both successful and failed async publications.
test "$(grep -Fc 'artworkCDNRequestID == requestID' "$root/Apollo/Audio/NowPlaying.swift")" -eq 3
grep -Fq 'artworkCDNRequestID = requestID' "$root/Apollo/Audio/NowPlaying.swift"
echo 'ARTWORK_CDN_OWNERSHIP_STATIC_PASS'
  echo 'S93_PHASE_PASS artwork'
fi

if [[ "$phase" == all ]]; then
echo 'S93_REGRESSION_LAB_PASS persistence=4 matching=4 queue=3 historicalEOF=2 terminalClock=1 eclipseIdentity=1 aacQuality=1 resolverFlow=1 matchCache=1 historicalQuality=1 configurationCache=1 configurationOwnership=1 upperCache=1 upperCacheRuntime=1 finalDispatch=1 podcastArtwork=1 artworkHistorical=1 artworkOwnership=1'
fi
