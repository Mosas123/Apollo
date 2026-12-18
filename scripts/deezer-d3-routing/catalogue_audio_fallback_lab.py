#!/usr/bin/env python3
"""Compile actual canonical playback resolution with deterministic provider fixtures."""
from pathlib import Path
import subprocess
import tempfile

source = Path("Apollo/Audio/PlaybackManager.swift").read_text()
start = source.index("    private func catalogueMetadataKey(")
end = source.index("    private func resolveFromNetwork(", start)
recovery = source[source.index("actor CatalogueProviderAttempts {"):source.index("// MARK: - Shared resolution lifecycle")]
resolver = source[start:end].replace("private func resolveCatalogueSong(", "func resolveCatalogueSong(", 1)
lossless_label = source[source.index("    private static func losslessLabel("):source.index("    /// Lossless always beats lossy.")]
quality_label = source[source.index("    private static func qualityLabel("):source.index("    /// A catalogue search is not evidence")]
resolver += lossless_label + quality_label
start = source.index("    private func permitsAddonAAC(")
end = source.index("    /// AAC 320 fallback from the add-ons.", start)
gate = source[start:end].replace("private func permitsAddonAAC(", "func permitsAddonAAC(", 1)
race = source[source.index("    private func resolveLossyBest("):source.index("    private func resolveLossyBestWithinBudget(")]
aac = source[source.index("    private func resolveAddonAAC("):source.index("    private func cacheUpgradeResult(")]
assert "losslessFallbackMode: losslessFallbackMode" in race
warm = source[source.index("    private func warmStreamSlice("):source.index("    private func warmHeadStreams(")]
assert "self.warmSearchJioSaavn(for:song,videoId:song.videoId)" in warm
assert "self.resolve(videoId:song.videoId,song:song)" not in warm
queue_warm = source[source.index("    private func prefetchUpcomingUpgrades("):source.index("    private static func losslessLabel(")]
assert "resolve(videoId: song.videoId, song: song)" not in queue_warm
assert "cataloguePriority: .background" in Path("Apollo/Audio/NowPlaying.swift").read_text()
assert "resolveAddonLossless(videoId: videoId, song: selected, preference: preference" in source
assert "guard let song = await enrichedLookupSong(for: videoId, provided: providedSong)" in source
assert aac.count("permitsAddonAAC(videoId: videoId, losslessFallbackMode: losslessFallbackMode)") == 2
assert "if losslessFallbackMode == nil { cacheUpgradeResult(result, for: videoId, song: song) }" in aac

harness = """
import Foundation
protocol SettingsOption {}
enum AudioQuality: String, Sendable { case auto, high, medium, low }
enum DownloadQuality: String, Sendable { case high, lossless }
final class SettingsStore: @unchecked Sendable {
    static let shared = SettingsStore()
    var activeStreamingMode: MusicQualityMode = .lossless
    var activeStreamingPreferHiRes = false
    var allowAutoLossless = true
    var activeStreamingAllowsLossless: Bool { activeStreamingMode.prefersLossless || (activeStreamingMode == .auto && allowAutoLossless) }
    var preferAtmos = false
    var effectiveAudioQuality: AudioQuality = .auto
    var downloadQuality: DownloadQuality = .high
    var hasMusicAddons = true
}
@MainActor final class MusicAddonsStore {
    static let shared = MusicAddonsStore()
    var configurationRevision = 0
}
struct Scope: Sendable, Equatable {
    let clientID = UUID()
    let revision = 0
}
struct Snapshot: Sendable { let scope: Scope }
struct SongItem: Sendable {
    struct Artist: Sendable { let name: String }
    let videoId: String
    var title = "Track"
    var album: String? = "Album"
    var duration = 200
    var isrc: String? = nil
    var isExplicit = false
    var artists: [Artist] = [.init(name: "Artist")]
}
struct PlaybackResult: Sendable, Equatable {
    var videoId: String
    var clientName: String
    var audioQuality: String
    var expiresInSeconds: Int32 = 0
    var bitrate: Int { audioQuality == "AUDIO_QUALITY_HIGH" ? 160_000 : (audioQuality == "AUDIO_QUALITY_LOW" ? 96_000 : 320_000) }
    var mimeType: String { audioQuality == "addon-cd" ? "audio/flac" : "audio/mp4" }
    var streamUrl: String { "https://example.invalid/" + clientName }
}
enum InnerTubeError: Error { case httpError(statusCode: Int, data: Data) }
struct TubeJSON: Sendable { let value: [SongItem] }
actor InnerTubeClient {
    static let apolloShared = InnerTubeClient()
    private let scope = Scope()
    enum Client: Sendable { case webRemix }
    func streamSessionSnapshot() async -> Snapshot { .init(scope: scope) }
    func search(query: String, params: String? = nil, continuation: String? = nil, client: Client) async throws -> TubeJSON {
        .init(value: [.init(videoId: "AAAAAAAAAAA")])
    }
}
enum SearchParser {
    enum Item { case song(SongItem), other }
    struct Section { let items: [Item] }
    static func catalogueSearchPage(from value: [SongItem]) -> (sections: [Section], continuation: String?) {
        ([.init(items: value.map(Item.song))], nil)
    }
}
actor StreamCache {
    static let shared = StreamCache()
    struct Context: Sendable {
        let audioQuality: AudioQuality
        let sessionScope: Scope
        let recordingEvidenceKey: String?
    }
    func get(videoId: String, context: Context) -> PlaybackResult? { nil }
    func set(videoId: String, result: PlaybackResult, context: Context) {}
}
struct CatalogueRecordingWitness: Sendable { @TaskLocal static var current: Self? }
enum DeezerCarrierHandoff {
    static func audioURL(_ result: PlaybackResult) -> URL? { URL(string: "https://example.invalid/audio") }
    static func searchQueries(for song: SongItem) -> [String] { ["fixture"] }
    static func candidates(for song: SongItem, rows: [SongItem]) -> [SongItem] { rows }
    static func rejectionSummary(for song: SongItem, rows: [SongItem]) -> String { "" }
    static func youtubeBindingRejection(_ result: PlaybackResult, carrier: SongItem, selected: SongItem) -> String? { nil }
    static func bindYouTube(_ result: PlaybackResult, carrier: SongItem, selected: SongItem) -> PlaybackResult? {
        var bound = result; bound.videoId = selected.videoId; return bound
    }
}
enum DeezerPlaybackBoundary {
    static func trackID(_ videoId: String) -> Int? {
        guard videoId.hasPrefix("deezer:track:") else { return nil }
        return Int(videoId.split(separator: ":").last ?? "")
    }
}
enum DeezerPlaybackUnavailableError: Error { case noSourceForSelectedQuality }
enum MusicCatalogError: Error { case unavailableTrack }
enum Log {
    struct Logger: Sendable { func info(_ line: String) {} }
    static let player = Logger()
}
enum EclipseStreamGate {
    enum Priority: Sendable, Equatable { case background, urgent }
    final class LookupPriority: Sendable { func promote() {} }
    @TaskLocal static var lookupPriority: LookupPriority?
}

actor PlaybackManager {
    let hasFLAC: Bool, hasHigh: Bool, hasTube: Bool, cancelAfterFLAC: Bool
    let changeModeAfterFLAC: Bool
    let tubeHigh: Bool
    var calls: [String] = []
    var tierPriorities: [EclipseStreamGate.Priority] = []
    private var recentCatalogue = RecentCataloguePlayback()
    private var catalogueFallbackCache: [String: (result: PlaybackResult, at: Date)] = [:]
    func upgradeTTL(for result: PlaybackResult) -> TimeInterval { 240 }
    func expireFallbacks() { catalogueFallbackCache = catalogueFallbackCache.mapValues { ($0.result, Date().addingTimeInterval(-91)) } }
    var allowsFastLossyStart = false
    var prefers320FastStart = false
    var addonPreference: Bool? { SettingsStore.shared.hasMusicAddons && (SettingsStore.shared.activeStreamingMode != .auto || SettingsStore.shared.activeStreamingAllowsLossless) ? true : nil }
    func cachedCatalogueWitness(_ song: SongItem) -> CatalogueRecordingWitness? { nil }
    func resolveCatalogueWitnessFallback(song: SongItem, audioQuality: AudioQuality, downloadQuality: DownloadQuality?, context: StreamCache.Context, recovery: CatalogueRecoveryContext.Attempt?, attempts: CatalogueProviderAttempts) async -> PlaybackResult? { nil }
    static func isHiResResult(_ result: PlaybackResult) -> Bool { false }
    init(flac: Bool, high: Bool, tube: Bool, cancel: Bool = false, changeMode: Bool = false, tubeHigh: Bool = false) {
        hasFLAC = flac; hasHigh = high; hasTube = tube
        cancelAfterFLAC = cancel; changeModeAfterFLAC = changeMode
        self.tubeHigh = tubeHigh
    }
    func promoteCatalogueLossless(videoId: String, priority: EclipseStreamGate.Priority) {}
    func resolutionKey(videoId: String, forDownload: Bool) -> String { videoId }
    private(set) var requestedTimeout: Duration?
    func sharedResolution(key: String, timeout: Duration? = nil, promoteExisting: Bool = false, onPromotion: (@Sendable () -> Void)? = nil, operation: @escaping @Sendable (isolated PlaybackManager) async throws -> PlaybackResult) async throws -> PlaybackResult {
        // This deterministic harness tests routing, not wall-clock expiry.
        // Retain the actual timeout argument for the contract assertion below.
        requestedTimeout = timeout
        return try await operation(self)
    }
    private var lateFLAC: PlaybackResult?
    func installLateFLAC(videoId: String) { lateFLAC = .init(videoId: videoId, clientName: "addon", audioQuality: "addon-cd") }
    func cachedUpgrade(videoId: String, metadataKey: String? = nil) async -> (result: PlaybackResult, age: TimeInterval)? {
        guard let lateFLAC, lateFLAC.videoId == videoId else { return nil }
        return (lateFLAC, 0)
    }
    static func isLosslessResult(_ result: PlaybackResult) -> Bool { result.audioQuality == "addon-cd" }
    func sharedAddonLosslessTask(videoId: String, song: SongItem? = nil, preference: Bool, priority: EclipseStreamGate.Priority) async -> Task<PlaybackResult?, Never> {
        precondition(song?.videoId == videoId, "canonical metadata must reach FLAC")
        tierPriorities.append(priority)
        calls.append("flac")
        let value: PlaybackResult? = hasFLAC ? .init(videoId: videoId, clientName: "addon", audioQuality: "addon-cd") : nil
        return Task { value }
    }
    func awaitWithBudget(_ task: Task<PlaybackResult?, Never>, seconds: Double) async -> PlaybackResult? {
        let result = await task.value
        if cancelAfterFLAC { withUnsafeCurrentTask { $0?.cancel() } }
        if changeModeAfterFLAC { SettingsStore.shared.activeStreamingMode = .high }
        return result
    }
    func resolveLossyBest(videoId: String, song: SongItem, priority: EclipseStreamGate.Priority,
                          losslessFallbackMode: MusicQualityMode?) async -> PlaybackResult? {
        tierPriorities.append(priority)
        calls.append("high:" + (losslessFallbackMode?.rawValue ?? "normal"))
        if let mode = losslessFallbackMode, SettingsStore.shared.hasMusicAddons {
            precondition(permitsAddonAAC(videoId: videoId, losslessFallbackMode: mode))
        }
        // Allow the lower-quality YouTube fixture to return before High.
        try? await Task.sleep(for:.milliseconds(40))
        guard !Task.isCancelled else { return nil }
        let provider = SettingsStore.shared.hasMusicAddons ? "addon" : "jiosaavn"
        let quality = provider == "addon" ? "addon-aac-320" : "jiosaavn-320"
        return hasHigh ? .init(videoId: videoId, clientName: provider, audioQuality: quality) : nil
    }
    func resolveFromNetwork(videoId: String, preferredFormat: Int?, forDownload: Bool,
                            downloadQuality: DownloadQuality, audioQuality: AudioQuality, bypassCache: Bool = false) async throws -> PlaybackResult {
        // Carrier cache bypass asserted through the actual canonical routing source.
        calls.append("tube:" + audioQuality.rawValue + (forDownload ? ":download" : ""))
        guard hasTube else { throw MusicCatalogError.unavailableTrack }
        // Fixture represents lower-quality audio when that is all that exists.
        return .init(videoId: videoId, clientName: "youtube", audioQuality: tubeHigh ? "AUDIO_QUALITY_HIGH" : "AUDIO_QUALITY_LOW")
    }
""" + resolver + gate + """
}
@main struct Lab {
    static func run(mode: MusicQualityMode, flac: Bool, high: Bool, tube: Bool,
                    expected: [String], expectedQuality: String?, download: Bool = false,
                    addons: Bool = true) async throws {
        SettingsStore.shared.activeStreamingMode = mode
        SettingsStore.shared.hasMusicAddons = addons
        SettingsStore.shared.effectiveAudioQuality = mode == .high ? .high : .auto
        let playback = PlaybackManager(flac: flac, high: high, tube: tube)
        let selected = SongItem(videoId: "deezer:track:9")
        do {
            let result = try await playback.resolveCatalogueSong(selected, forDownload: download, downloadQuality: .high)
            precondition(result.videoId == selected.videoId && result.audioQuality == expectedQuality)
        } catch DeezerPlaybackUnavailableError.noSourceForSelectedQuality {
            precondition(expectedQuality == nil && mode.prefersLossless && !download)
        }
        let timeout = await playback.requestedTimeout
        precondition(timeout == (download ? nil : Duration.seconds(45)), "unexpected canonical resolution timeout")
        let actual = await playback.calls
        if mode == .auto {
            // A first-verified race may cancel a peer before its request starts.
            precondition(actual.contains("tube:auto") && !actual.contains("flac"))
            precondition(Set(actual).isSubset(of:Set(expected)))
        } else {
            precondition(actual.sorted() == expected.sorted(), "calls: " + actual.joined(separator: ","))
        }
        if expected.first == "flac" && mode != .auto { precondition(actual.first == "flac") }
        precondition(SettingsStore.shared.activeStreamingMode == mode)
    }
    static func main() async throws {
        for mode in [MusicQualityMode.lossless, .cd] {
            try await run(mode: mode, flac: true, high: true, tube: true, expected: ["flac"], expectedQuality: "addon-cd")
            try await run(mode: mode, flac: false, high: true, tube: true, expected: ["flac", "high:" + mode.rawValue, "tube:auto"], expectedQuality: "addon-aac-320")
            try await run(mode: mode, flac: false, high: false, tube: true, expected: ["flac", "high:" + mode.rawValue, "tube:auto"], expectedQuality: "AUDIO_QUALITY_LOW")
            try await run(mode: mode, flac: false, high: false, tube: false, expected: ["flac", "high:" + mode.rawValue, "tube:auto"], expectedQuality: nil)
        }
        try await run(mode: .lossless, flac: false, high: true, tube: true, expected: ["high:lossless", "tube:auto"], expectedQuality: "jiosaavn-320", addons: false)
        try await run(mode: .high, flac: true, high: true, tube: true, expected: ["high:normal", "tube:high"], expectedQuality: "addon-aac-320")
        SettingsStore.shared.allowAutoLossless = false
        try await run(mode: .auto, flac: true, high: false, tube: true, expected: ["high:normal", "tube:auto"], expectedQuality: "AUDIO_QUALITY_LOW")
        let autoSeed = SongItem(videoId: "deezer:track:9")
        let staleAuto = PlaybackManager(flac:true,high:false,tube:true)
        await staleAuto.installLateFLAC(videoId:autoSeed.videoId)
        let optedOut = try await staleAuto.resolveCatalogueSong(autoSeed,forDownload:false,downloadQuality:nil)
        precondition(optedOut.audioQuality == "AUDIO_QUALITY_LOW")
        let optedOutCalls = await staleAuto.calls
        precondition(!optedOutCalls.contains("flac"))
        SettingsStore.shared.allowAutoLossless = true
        let autoFLAC = PlaybackManager(flac:true,high:false,tube:false)
        let optedIn = try await autoFLAC.resolveCatalogueSong(autoSeed,forDownload:false,downloadQuality:nil)
        precondition(optedIn.audioQuality == "addon-cd")
        try await run(mode: .off, flac: true, high: true, tube: true, expected: ["tube:auto"], expectedQuality: "AUDIO_QUALITY_LOW")
        try await run(mode: .lossless, flac: true, high: true, tube: true, expected: ["tube:auto:download"], expectedQuality: "AUDIO_QUALITY_LOW", download: true)
        SettingsStore.shared.activeStreamingMode = .lossless
        SettingsStore.shared.hasMusicAddons = true
        let gate = PlaybackManager(flac: false, high: false, tube: false)
        let canonical = await gate.permitsAddonAAC(videoId: "deezer:track:9", losslessFallbackMode: .lossless)
        let external = await gate.permitsAddonAAC(videoId: "AAAAAAAAAAA", losslessFallbackMode: .lossless)
        let stale = await gate.permitsAddonAAC(videoId: "deezer:track:9", losslessFallbackMode: .cd)
        let ordinary = await gate.permitsAddonAAC(videoId: "deezer:track:9", losslessFallbackMode: nil)
        precondition(canonical && !external && !stale && !ordinary)
        let cancelled = PlaybackManager(flac: false, high: true, tube: true, cancel: true)
        let task = Task {
            do {
                _ = try await cancelled.resolveCatalogueSong(.init(videoId: "deezer:track:9"), forDownload: false, downloadQuality: nil)
                fatalError("cancelled resolution completed")
            } catch is CancellationError {} catch { fatalError("wrong error") }
        }
        await task.value
        let cancelledCalls = await cancelled.calls
        precondition(cancelledCalls == ["flac"])
        let changed = PlaybackManager(flac: false, high: true, tube: true, changeMode: true)
        do {
            _ = try await changed.resolveCatalogueSong(.init(videoId: "deezer:track:9"), forDownload: false, downloadQuality: nil)
            fatalError("stale resolution completed")
        } catch is CancellationError {}
        let changedCalls = await changed.calls
        precondition(changedCalls == ["flac"])
        // Real cache implementation is extracted with the resolver. Check
        // completion reuse, TTL, metadata scope, and setting isolation.
        SettingsStore.shared.activeStreamingMode = .lossless
        SettingsStore.shared.effectiveAudioQuality = .auto
        SettingsStore.shared.hasMusicAddons = true
        let warm = PlaybackManager(flac: false, high: true, tube: true)
        let seed = SongItem(videoId: "deezer:track:9")
        _ = try await warm.resolveCatalogueSong(seed, forDownload: false, downloadQuality: nil)
        _ = try await warm.resolveCatalogueSong(seed, forDownload: false, downloadQuality: nil)
        let reused = await warm.calls
        precondition(reused.sorted() == ["flac","high:lossless","tube:auto"].sorted())
        var changedSong = seed
        changedSong.title = "Track (Remix)"
        _ = try await warm.resolveCatalogueSong(changedSong, forDownload: false, downloadQuality: nil)
        let distinct = await warm.calls
        precondition(distinct.sorted() == ["flac","high:lossless","tube:auto","flac","high:lossless","tube:auto"].sorted())
        await warm.expireFallbacks()
        _ = try await warm.resolveCatalogueSong(seed, forDownload: false, downloadQuality: nil)
        let expired = await warm.calls
        precondition(expired.count == 9)
        SettingsStore.shared.activeStreamingMode = .high
        _ = try await warm.resolveCatalogueSong(seed, forDownload: false, downloadQuality: nil)
        let changedModeCalls = await warm.calls
        precondition(changedModeCalls.count == 11 && Array(changedModeCalls.suffix(2)).sorted() == ["high:normal","tube:auto"].sorted())
        SettingsStore.shared.activeStreamingMode = .lossless
        await warm.installLateFLAC(videoId: seed.videoId)
        let preferred = try await warm.resolveCatalogueSong(seed, forDownload: false, downloadQuality: nil)
        precondition(preferred.audioQuality == "addon-cd")
        let afterLate = await warm.calls
        precondition(afterLate == changedModeCalls)
        let background = PlaybackManager(flac: false, high: true, tube: true)
        _ = try await background.resolveCatalogueSong(seed, forDownload: false, downloadQuality: nil, priority: .background)
        let bgPriorities = await background.tierPriorities
        precondition(bgPriorities == [.background, .background])
        // Reproduce the exact original failure: cached addon URL is valid
        // for matching but fails in the renderer; a fresh lookup repeats it.
        SettingsStore.shared.activeStreamingMode = .high
        SettingsStore.shared.effectiveAudioQuality = .high
        let retry = PlaybackManager(flac: false, high: true, tube: true)
        let failed = try await retry.resolveCatalogueSong(seed, forDownload: false, downloadQuality: nil)
        let attempt = CatalogueRecoveryContext.Attempt(videoId: seed.videoId, failedURL: failed.streamUrl)!
        let fresh = try await CatalogueRecoveryContext.$current.withValue(attempt) {
            try await retry.resolveCatalogueSong(seed, forDownload:false, downloadQuality:nil)
        }
        precondition(fresh.clientName == "youtube" && fresh.streamUrl != failed.streamUrl)
        let retryCalls = await retry.calls
        precondition(retryCalls.sorted() == ["high:normal","tube:high","high:normal","tube:high"].sorted())
        precondition(CatalogueRecoveryContext.current == nil)
        // Same URL on every provider must fail once rather than dispatch it.
        let allBad = PlaybackManager(flac:false, high:true, tube:false)
        do {
            _ = try await CatalogueRecoveryContext.$current.withValue(attempt) {
                try await allBad.resolveCatalogueSong(seed, forDownload:false, downloadQuality:nil)
            }
            fatalError("reused failed URL")
        } catch MusicCatalogError.unavailableTrack {}
        let unaffected = try await CatalogueRecoveryContext.$current.withValue(attempt) {
            try await retry.resolveCatalogueSong(.init(videoId:"deezer:track:10"), forDownload:false, downloadQuality:nil)
        }
        precondition(unaffected.clientName == "addon")
        let highTube = PlaybackManager(flac:false,high:true,tube:true,tubeHigh:true)
        let tubeWinner = try await highTube.resolveCatalogueSong(seed,forDownload:false,downloadQuality:nil)
        precondition(tubeWinner.clientName == "youtube" && tubeWinner.audioQuality == "AUDIO_QUALITY_HIGH")
        SettingsStore.shared.activeStreamingMode = .auto
        let auto = PlaybackManager(flac:false,high:true,tube:true)
        let autoWinner = try await auto.resolveCatalogueSong(seed,forDownload:false,downloadQuality:nil)
        precondition(autoWinner.clientName == "youtube" && autoWinner.audioQuality == "AUDIO_QUALITY_LOW")
        let lower: @Sendable () async -> Int? = { 1 }
        let stalled: @Sendable () async -> Int? = {
            try? await Task.sleep(for:.seconds(5))
            return nil
        }
        let backup = await FirstAvailablePlaybackRace.value(timeout:.milliseconds(250),
            operations:[lower,stalled],preferred:{ $0 == 2 })
        precondition(backup == 1, "verified lower-quality candidate must survive preferred-tier deadline")
        print("R8_APOLLOTUBE_PEER_ROUTING_PASS highPreferred=true youtubeHighWins=true autoFirstVerified=true offAndDownloadUnchanged=true noSerialRetry=true")
        print("R8_RECOVERY_ROUTING_PASS failedURLExcluded=true otherIDUnaffected=true exhaustedFailsClosed=true")
        print("QA007_CATALOGUE_AUDIO_FALLBACK_PASS")
    }
}
"""
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory) / "CatalogueAudioFallbackLab.swift"
    exe = Path(directory) / "qa007"
    path.write_text(harness + "\n" + recovery)
    subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library",
                    "Apollo/Settings/MusicQualityMode.swift", "Apollo/Audio/PlaybackIntentGuard.swift", str(path), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
