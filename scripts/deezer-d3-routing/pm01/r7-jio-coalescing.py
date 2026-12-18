#!/usr/bin/env python3
"""R7.4: execute actual Jio wrapper, metadata cache and resolution registry with a controlled network seam."""
from pathlib import Path
import subprocess
import tempfile

source = Path("Apollo/Audio/PlaybackManager.swift").read_text()
def method(name):
    start = source.index("    private func " + name + "(")
    end = source.index("\n    }", start) + len("\n    }")
    return source[start:end]
methods = "\n".join(method(name) for name in (
    "canonicalJioKey", "catalogueMetadataKey", "cachedCanonicalJio", "revalidateRecentCanonicalJio", "admitCanonicalJioWarm",
    "invalidateCanonicalJio", "resolveJioSaavnFallback", "resolveCanonicalJioWorker", "cacheJioResult"
))
registry = source[source.index("struct RecentCataloguePlayback {"):]

intent = Path("Apollo/Audio/PlaybackIntentGuard.swift").read_text()
race = intent[intent.index("enum FirstAvailablePlaybackRace {"):intent.index("/// Queue warming is owned by a renderer-confirmed catalogue selection")]
fixture = r'''
import Foundation
struct YTArtist: Sendable { var name: String }
struct SongItem: Sendable {
    var videoId = "deezer:track:42"
    var catalogID: String? = "deezer:track:42"
    var title = "Track"
    var album: String? = "Release"
    var duration = 200
    var isrc: String? = "USAAA2600001"
    var isExplicit = false
    var artists = [YTArtist(name: "Band")]
}
struct PlaybackResult: Sendable {
    let videoId: String
    let version: String
    var clientName: String { "jiosaavn" }
    var expiresInSeconds: Int { 0 }
    var streamUrl: String { "https://example.invalid/" + version }
}
enum MusicPlaybackIdentity {
    static func isExternal(_ id: String) -> Bool { false }
    static func isLegacyPencari(_ id: String) -> Bool { false }
}
enum DeezerPlaybackBoundary {
    static func trackID(_ id: String) -> Int? {
        guard id.hasPrefix("deezer:track:") else { return nil }
        return Int(id.dropFirst("deezer:track:".count))
    }
}
enum DeezerCarrierHandoff { static func audioURL(_ result: PlaybackResult) -> URL? { URL(fileURLWithPath:"/fixture") } }
enum PlaybackCachePolicy { static func isFresh(age: TimeInterval, ttl: TimeInterval) -> Bool { age >= 0 && age < ttl } }
enum Log {
    struct Player: Sendable { func info(_ text: String) {} }
    static let player = Player()
}
actor PlaybackManager {
    private let canonicalJioRegistry = SharedPlaybackResolution<PlaybackResult?>()
    private var recentCatalogue = RecentCataloguePlayback()
    private static func verifiedStreamURL(_ raw: String) async -> URL? { URL(string:raw) }
    private var canonicalJioCache: [String: (result: PlaybackResult, at: Date)] = [:]
    private var canonicalJioWarmAttempts: [String: ContinuousClock.Instant] = [:]
    private var searchWarmLossyCache: [String: (result: PlaybackResult, at: Date)] = [:]
    private(set) var networkCalls = 0
    private var miss = false
    private func upgradeTTL(for result: PlaybackResult) -> TimeInterval { 300 }
    private func enrichedLookupSong(for videoId: String, provided: SongItem?) async -> SongItem? { provided }
    private func resolveJioSaavnNetwork(videoId: String, song: SongItem, canonicalKey: String?) async -> PlaybackResult? {
        networkCalls += 1
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return nil }
        guard !Task.isCancelled, !miss else { return nil }
        let result = PlaybackResult(videoId: videoId, version: song.title + ":" + song.artists.map(\.name).joined(separator:","))
        cacheJioResult(result, videoId: videoId, canonicalKey: canonicalKey)
        return result
    }
'''
helpers = r'''
    func resolve(_ song: SongItem, warm: Bool = false) async -> PlaybackResult? {
        await resolveJioSaavnFallback(videoId: song.videoId, song: song, backgroundWarm: warm)
    }
    func count(_ song: SongItem) async -> Int {
        await canonicalJioRegistry.consumerCount(for: canonicalJioKey(song))
    }
    func retry(_ song: SongItem) async { await invalidateCanonicalJio(videoId: song.videoId) }
    func expire(_ song: SongItem) { canonicalJioCache[canonicalJioKey(song)]?.at = Date().addingTimeInterval(-301) }
    func forceMiss(_ value: Bool) { miss = value }
    func key(_ song: SongItem) -> String { canonicalJioKey(song) }
    func checkWarmCap() {
        let instant = ContinuousClock.now
        for i in 0..<50 { precondition(admitCanonicalJioWarm(key:"warm-\(i)",now:instant)) }
        precondition(canonicalJioWarmAttempts.count == 40)
        precondition(!admitCanonicalJioWarm(key:"warm-49",now:instant))
        precondition(admitCanonicalJioWarm(key:"warm-49",now:instant + .seconds(5)))
    }
}
@main struct R7JioLab {
    static func wait(_ predicate: @escaping @Sendable () async -> Bool) async {
        for _ in 0..<100 {
            if await predicate() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        fatalError("condition did not become true")
    }
    static func main() async {
        let song = SongItem()
        let p = PlaybackManager()
        let warm = Task { await p.resolve(song,warm:true) }
        await wait { await p.count(song) == 1 }
        let foreground = Task { await p.resolve(song) }
        await wait { await p.count(song) == 2 }
        warm.cancel()
        let warmResult = await warm.value
        let foregroundResult = await foreground.value
        let initialCalls = await p.networkCalls
        precondition(warmResult == nil && foregroundResult != nil && initialCalls == 1)
        let cached = await p.resolve(song)
        let afterCache = await p.networkCalls
        precondition(cached != nil && afterCache == 1)
        print("R7_JIO_PASS shared warm/foreground cancellation and cache")
        var variant = song
        variant.title = "Track (Remix)"
        let other = await p.resolve(variant)
        let variantCalls = await p.networkCalls
        precondition(other?.version.contains("Remix") == true && variantCalls == 2)
        let originalKey = await p.key(song)
        let variantKey = await p.key(variant)
        precondition(originalKey != variantKey)
        await p.expire(song)
        let expired = await p.resolve(song)
        let expiredCalls = await p.networkCalls
        precondition(expired != nil && expiredCalls == 3)
        await p.retry(song)
        let retried = await p.resolve(song)
        let retryCalls = await p.networkCalls
        precondition(retried != nil && retryCalls == 4)
        print("R7_JIO_PASS metadata isolation, TTL and explicit retry")

        let q = PlaybackManager()
        let cancelled = Task { await q.resolve(song,warm:true) }
        await wait { await q.count(song) == 1 }
        cancelled.cancel()
        _ = await cancelled.value
        await wait { await q.count(song) == 0 }
        let deferred = await q.resolve(song,warm:true)
        let beforeForeground = await q.networkCalls
        precondition(deferred == nil && beforeForeground <= 1)
        let recovered = await q.resolve(song)
        let afterForeground = await q.networkCalls
        precondition(recovered != nil && afterForeground == beforeForeground + 1)
        print("R7_JIO_PASS warm-only suppression cannot block foreground")

        let r = PlaybackManager()
        await r.forceMiss(true)
        let miss = await r.resolve(song)
        await r.forceMiss(false)
        let fresh = await r.resolve(song)
        let missCalls = await r.networkCalls
        precondition(miss == nil && fresh != nil && missCalls == 2)
        let s = PlaybackManager()
        let old = Task { await s.resolve(song) }
        await wait { await s.count(song) == 1 }
        await s.retry(song)
        let invalidated = await old.value
        let new = await s.resolve(song)
        precondition(invalidated == nil && new != nil)
        await s.checkWarmCap()
        print("R7_JIO_PASS no negative playback cache, explicit invalidation, warm cap")
        print("R7_JIO_COALESCING_PASS networkFixture=true")
    }
}
'''
with tempfile.TemporaryDirectory() as d:
    path=Path(d)/"R7JioLab.swift"
    path.write_text(fixture+methods+helpers+registry+race)
    exe=Path(d)/"run"
    subprocess.run(["swiftc","-swift-version","6","-warnings-as-errors","-parse-as-library",str(path),"-o",str(exe)],check=True)
    subprocess.run([str(exe)],check=True)
