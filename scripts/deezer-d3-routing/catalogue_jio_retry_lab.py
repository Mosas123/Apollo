#!/usr/bin/env python3
"""Exercise the actual Jio resolver with deterministic probe failures."""
from pathlib import Path
import subprocess
import tempfile

source = Path("Apollo/Audio/PlaybackManager.swift").read_text()
start = source.index("    private func canonicalJioKey(")
end = source.index("    /// JioSaavn and the add-on AAC", start)
metadata_start = source.index("    private func catalogueMetadataKey(")
metadata_end = source.index("\n    }", metadata_start) + len("\n    }")
operation = source[metadata_start:metadata_end] + "\n" + source[start:end].replace("private func resolveJioSaavnFallback", "func resolveJioSaavnFallback", 1)
registry = source[source.index("struct RecentCataloguePlayback {"):]

intent = Path("Apollo/Audio/PlaybackIntentGuard.swift").read_text()
race = intent[intent.index("enum FirstAvailablePlaybackRace {"):intent.index("/// Queue warming is owned by a renderer-confirmed catalogue selection")]
harness = """
import Foundation
struct Artist: Sendable { let name: String }
struct SongItem: Sendable {
    let videoId: String, title: String, artists: [Artist], duration: Int
    var album: String? { "Album" }
    var isrc: String? { nil }
    var isExplicit: Bool { false }
    var catalogID: String? { videoId.hasPrefix("deezer:track:") ? videoId : nil }
    var artistNamesDisplay: String { artists.map(\\.name).joined(separator: ", ") }
}
enum DeezerPlaybackBoundary {
    static func trackID(_ id: String) -> Int? { id.hasPrefix("deezer:track:") ? 1 : nil }
}
enum DeezerCarrierHandoff {
    static func audioURL(_ result: PlaybackResult) -> URL? { URL(string: result.streamUrl) }
    static func searchQueries(for song: SongItem) -> [String] { ["first", "second", "third"] }
    static func jioRankedCandidates(_ song: SongItem, rows: [MusicCatalogTrack]) -> [MusicCatalogTrack] { rows }
    static func jioRejection(_ song: SongItem, _ track: MusicCatalogTrack) -> String? {
        track.title == song.title ? nil : "title"
    }
}
enum PlaybackCachePolicy {
    static func isFresh(age: Double, ttl: Double) -> Bool { age < ttl }
}
enum Log {
    struct Logger: Sendable { func info(_ line: String) {} }
    static let player = Logger()
}
actor Recorder {
    static let shared = Recorder()
    var calls: [String] = []
    var available = Set<String>()
    var firstQueryMiss = false
    func reset(_ available: Set<String>, firstQueryMiss: Bool = false) {
        calls = []; self.available = available; self.firstQueryMiss = firstQueryMiss
    }
    func record(_ call: String) { calls.append(call) }
    func verify(_ id: String) -> Bool { available.contains(id) }
}
struct JioSaavnClient {
    func search(query: String, limit: Int) async throws -> [MusicCatalogTrack] {
        await Recorder.shared.record("search:" + query)
        let firstQueryMiss = await Recorder.shared.firstQueryMiss
        let ids = firstQueryMiss && query == "first" ? ["wrong"] : ["wrong","first","second","third"]
        return ids.map { id in
            MusicCatalogTrack(id:.init(source:.jiosaavn,rawValue:id),title:id == "wrong" ? "Other song" : "Dracula",
                artist:"Tame Impala",durationSeconds:209,artworkURL:nil,permalinkURL:nil,isStreamable:true)
        }
    }
    func resolveStreamURL(for id: String) async throws -> URL {
        await Recorder.shared.record("resolve:" + id)
        return URL(string:"https://example.invalid/" + id)!
    }
}
actor PlaybackManager {
    let song: SongItem
    init(_ id: String) { song = SongItem(videoId:id,title:"Dracula",artists:[Artist(name:"Tame Impala")],duration:209) }
    private let canonicalJioRegistry = SharedPlaybackResolution<PlaybackResult?>()
    private var recentCatalogue = RecentCataloguePlayback()
    func markRecentAndAge(_ seconds: Double) {
        recentCatalogue.record(song.videoId)
        canonicalJioCache = canonicalJioCache.mapValues { ($0.result, Date().addingTimeInterval(-seconds)) }
    }
    private var canonicalJioCache: [String:(result: PlaybackResult, at: Date)] = [:]
    private var canonicalJioWarmAttempts: [String: ContinuousClock.Instant] = [:]
    var searchWarmLossyCache: [String:(result: PlaybackResult, at: Date)] = [:]
    func upgradeTTL(for result: PlaybackResult) -> Double { 240 }
    func enrichedLookupSong(for id: String, provided: SongItem?) async -> SongItem? { provided ?? song }
    func rememberSourceName(_ name: String, for id: String) {}
    static func bestCatalogMatch(_ tracks: [MusicCatalogTrack], title: String, artist: String, duration: Int) -> MusicCatalogTrack? {
        tracks.first { $0.title == title }
    }
    static func verifiedStreamURL(_ raw: String) async -> URL? {
        guard let url = URL(string:raw) else { return nil }
        return await Recorder.shared.verify(url.lastPathComponent) ? url : nil
    }
""" + operation + """
}
@main struct Lab {
    static func main() async {
        await Recorder.shared.reset(["second"])
        let player = PlaybackManager("deezer:track:1")
        let result = await player.resolveJioSaavnFallback(videoId:"deezer:track:1")
        precondition(result?.videoId == "deezer:track:1")
        precondition(result?.streamUrl.hasSuffix("/second") == true)
        let firstCalls = await Recorder.shared.calls
        precondition(firstCalls == ["search:first","resolve:first","resolve:second"])
        let cached = await player.resolveJioSaavnFallback(videoId:"deezer:track:1")
        let cacheCalls = await Recorder.shared.calls
        precondition(cached?.streamUrl == result?.streamUrl && cacheCalls == firstCalls)
        await player.markRecentAndAge(300)
        await Recorder.shared.reset(["second"])
        let revalidated = await player.resolveJioSaavnFallback(videoId:"deezer:track:1")
        let revalidationCalls = await Recorder.shared.calls
        precondition(revalidated?.streamUrl == result?.streamUrl && revalidationCalls.isEmpty)
        await player.markRecentAndAge(300)
        await Recorder.shared.reset(["first"])
        let replaced = await player.resolveJioSaavnFallback(videoId:"deezer:track:1")
        let replacementCalls = await Recorder.shared.calls
        precondition(replaced?.streamUrl.hasSuffix("/first") == true && replacementCalls == ["search:first","resolve:first"])
        await player.markRecentAndAge(1801)
        await Recorder.shared.reset(["second"])
        let oldExpired = await player.resolveJioSaavnFallback(videoId:"deezer:track:1")
        let oldCalls = await Recorder.shared.calls
        precondition(oldExpired?.streamUrl.hasSuffix("/second") == true && !oldCalls.isEmpty)
        var history = RecentCataloguePlayback()
        for index in 0...10 { history.record("id" + String(index)) }
        precondition(history.ids.count == 10 && !history.ids.contains("id0"))
        history.record("id1")
        precondition(history.ids.first == "id1" && history.ids.count == 10)
        let dates = ["id1": Date.distantPast, "id0": Date()]
        precondition(history.evictionKey(in: dates, id: { $0 == Date.distantPast ? "id1" : "id0" }, date: { $0 }) == "id0")
        precondition(!RecentCataloguePlayback.hasUsableExpiry("https://example.invalid/a?expire=1700000000"))
        print("RECENT_PLAYBACK_CACHE_PASS")
        await Recorder.shared.reset(["second"], firstQueryMiss:true)
        let alternate = await PlaybackManager("deezer:track:3").resolveJioSaavnFallback(videoId:"deezer:track:3")
        let alternateCalls = await Recorder.shared.calls
        precondition(alternate?.streamUrl.hasSuffix("/second") == true)
        precondition(alternateCalls == ["search:first","search:second","resolve:first","resolve:second"])
        await Recorder.shared.reset(["second"])
        let mismatched = await player.resolveJioSaavnFallback(videoId:"deezer:track:6")
        let mismatchCalls = await Recorder.shared.calls
        precondition(mismatched == nil && mismatchCalls.isEmpty)
        let external = await player.resolveJioSaavnFallback(videoId:"jiosaavn:external")
        let pencari = await player.resolveJioSaavnFallback(videoId:"pencari:old")
        let excludedCalls = await Recorder.shared.calls
        precondition(external == nil && pencari == nil && excludedCalls.isEmpty)
        await Recorder.shared.reset([])
        let miss = await PlaybackManager("deezer:track:2").resolveJioSaavnFallback(videoId:"deezer:track:2")
        precondition(miss == nil)
        let boundedCalls = await Recorder.shared.calls
        precondition(boundedCalls == ["search:first","resolve:first","resolve:second"])
        await Recorder.shared.reset(["second"])
        let legacy = await PlaybackManager("AAAAAAAAAAA").resolveJioSaavnFallback(videoId:"AAAAAAAAAAA")
        precondition(legacy == nil)
        let legacyCalls = await Recorder.shared.calls
        precondition(legacyCalls == ["search:Tame Impala Dracula","resolve:first"])
        // Recover from the first real URL and choose the second independently
        // verified candidate, even if the first URL is still reachable.
        await Recorder.shared.reset(["first","second"])
        let recovering = PlaybackManager("deezer:track:99")
        let initial = await recovering.resolveJioSaavnFallback(videoId:"deezer:track:99")
        precondition(initial?.streamUrl.hasSuffix("/first") == true)
        let attempt = CatalogueRecoveryContext.Attempt(videoId:"deezer:track:99",failedURL:initial?.streamUrl)!
        let repaired = await CatalogueRecoveryContext.$current.withValue(attempt) {
            await recovering.resolveJioSaavnFallback(videoId:"deezer:track:99")
        }
        precondition(repaired?.streamUrl.hasSuffix("/second") == true)
        let recoveryCalls = await Recorder.shared.calls
        precondition(recoveryCalls == ["search:first","resolve:first","search:first","resolve:first","resolve:second"])
        print("R8_JIO_RECOVERY_PASS")
        print("CATALOGUE_JIO_RETRY_PASS canonical_retry=true alternate_query=true cache=true identity_guard=true legacy=true")
    }
}
"""
with tempfile.TemporaryDirectory() as directory:
    swift = Path(directory) / "JioRetryLab.swift"
    exe = Path(directory) / "jio-retry"
    swift.write_text(harness + "\n" + registry + "\n" + race)
    subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library",
                    "Apollo/Core/MusicSources/MusicCatalog.swift",
                    "ApolloTube/ApolloTube/Streaming/PlaybackResult.swift", str(swift), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
