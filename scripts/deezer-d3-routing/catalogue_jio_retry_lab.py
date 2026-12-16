#!/usr/bin/env python3
"""Exercise the actual Jio resolver with deterministic probe failures."""
from pathlib import Path
import subprocess
import tempfile

source = Path("Apollo/Audio/PlaybackManager.swift").read_text()
start = source.index("    private func resolveJioSaavnFallback(")
end = source.index("    /// JioSaavn and the add-on AAC", start)
operation = source[start:end].replace("private func resolveJioSaavnFallback", "func resolveJioSaavnFallback", 1)
harness = """
import Foundation
struct Artist: Sendable { let name: String }
struct SongItem: Sendable {
    let videoId: String, title: String, artists: [Artist], duration: Int
    var catalogID: String? { videoId.hasPrefix("deezer:track:") ? videoId : nil }
    var artistNamesDisplay: String { artists.map(\\.name).joined(separator: ", ") }
}
enum DeezerPlaybackBoundary {
    static func trackID(_ id: String) -> Int? { id.hasPrefix("deezer:track:") ? 1 : nil }
}
enum DeezerCarrierHandoff {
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
    func reset(_ available: Set<String>) { calls = []; self.available = available }
    func record(_ call: String) { calls.append(call) }
    func verify(_ id: String) -> Bool { available.contains(id) }
}
struct JioSaavnClient {
    func search(query: String, limit: Int) async throws -> [MusicCatalogTrack] {
        await Recorder.shared.record("search:" + query)
        return ["wrong","first","second","third"].map { id in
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
        print("CATALOGUE_JIO_RETRY_PASS")
    }
}
"""
with tempfile.TemporaryDirectory() as directory:
    swift = Path(directory) / "JioRetryLab.swift"
    exe = Path(directory) / "jio-retry"
    swift.write_text(harness)
    subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library",
                    "Apollo/Core/MusicSources/MusicCatalog.swift",
                    "ApolloTube/ApolloTube/Streaming/PlaybackResult.swift", str(swift), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
