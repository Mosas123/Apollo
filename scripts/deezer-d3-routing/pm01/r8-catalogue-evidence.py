#!/usr/bin/env python3
"""Exercise the exact production enrichment methods and shared lifecycle with native Deezer cache."""
from pathlib import Path
import subprocess
import sys
import tempfile

source = Path("Apollo/Audio/PlaybackManager.swift").read_text()
queue_context = "--queue-context" in sys.argv
if queue_context:
    now = Path("Apollo/Audio/NowPlaying.swift").read_text()
    queue = Path("Apollo/Audio/PlaybackQueue.swift").read_text()
    native = Path("Apollo/Catalog/Deezer/DeezerNativeTransport.swift").read_text()
    current = now[now.index("    func playCurrentSong("):now.index("    func update(")]
    assert current.index("update(with: song)") < current.index("playbackResolutionTask = Task")
    update = now[now.index("    func update("):now.index("    func beginTransition(")]
    assert "preloadNextTrack()" in update
    assert "for offset in 1...2" in now and "cataloguePriority: .background" in now
    assert 'play([song], log: Log.player, context: "Start radio seed")' in queue
    assert "DeezerUnifiedCatalogue(exchange:exchange)" in native
methods = source[source.index("    private func projectCatalogueEvidence("):source.index("    /// Stable per-launch session id")]
methods = methods.replace("private func enrichedCatalogueSelection(", "func enrichedCatalogueSelection(", 1)
registry = source[source.index("actor SharedPlaybackResolution<Value: Sendable>"):]
assert "let verifiedSelection = await enrichedCatalogueSelection(selected)" in source
assert "return try await resolveCatalogueSong(verifiedSelection," in source
assert "recordingEvidenceKey:metadataKey" in source
assert "entry.metadataKey == resolvedKey" in source
assert "inflightLosslessMetadata[videoId] == metadataKey" in source
assert "inflightLossyMetadata[videoId] == metadataKey" in source
harness = r'''
import Foundation

struct YTArtist: Sendable, Equatable { var name: String; var id: String? }
struct SongItem: Sendable, Equatable {
    var videoId: String
    var catalogID: String?
    var title = "Sparse"
    var artists = [YTArtist(name:"Primary",id:nil)]
    var album: String? = "Old Album"
    var albumId: String? = "old"
    var duration = 225
    var isrc: String? = "USABC1234567"
    var isExplicit = true
    var thumbnailUrl: String? = "keep"
}
enum DeezerPlaybackBoundary {
    static func trackID(_ value: String) -> Int64? {
        guard value.hasPrefix("deezer:track:") else { return nil }
        return Int64(value.dropFirst("deezer:track:".count))
    }
}
enum Log {
    struct Logger: Sendable { func info(_ line: String) {} }
    static let player = Logger()
}
actor DetailExchange {
    private var counts: [String:Int] = [:]
    private var blocked: [String: CheckedContinuation<Void, Never>] = [:]
    func isBlocked(_ id: String) -> Bool { blocked[id] != nil }
    func release(_ id: String) { blocked.removeValue(forKey:id)?.resume() }
    func count(_ id: String) -> Int { counts[id, default:0] }
    func send(_ request: URLRequest) async throws -> DeezerHTTPPayload {
        let id = request.url?.lastPathComponent ?? ""
        counts[id, default:0] += 1
        if ["51","52","54"].contains(id) {
            await withCheckedContinuation { continuation in blocked[id] = continuation }
        }
        try await Task.sleep(for:.milliseconds(120))
        if id == "44" && counts[id] == 1 {
            return DeezerHTTPPayload(status:503,mimeType:"application/json",body:Data())
        }
        let data = """
        {"id":\(id),"title":"Verified","artist":{"id":1,"name":"Primary"},"contributors":[{"id":1,"name":"Primary","role":"Main"},{"id":2,"name":"A & B","role":"Featured"},{"id":3,"name":"Writer","role":"Writer"}]}
        """
        return DeezerHTTPPayload(status:200,mimeType:"application/json",body:Data(data.utf8))
    }
}
enum DeezerNativeTransport {
    static let transport = DetailExchange()
    static let sharedCatalogue: DeezerUnifiedCatalogue? = DeezerUnifiedCatalogue(exchange:{ request in
        try await transport.send(request)
    })
}
actor PlaybackManager {
    private let catalogueEvidenceRegistry = SharedPlaybackResolution<DeezerRecordingEvidence>()
'''
test = r'''
}
@main struct R8EvidenceTest {
    static func main() async {
        let manager = PlaybackManager()
        let source = SongItem(videoId:"deezer:track:42",catalogID:"deezer:track:42")
        async let a = manager.enrichedCatalogueSelection(source)
        async let b = manager.enrichedCatalogueSelection(source)
        let (first,second) = await (a,b)
        precondition(first == second && first.title == "Verified")
        precondition(first.artists.map(\.name) == ["Primary","A & B"])
        precondition(first.artists[1].id == "deezer:artist:2")
        precondition(first.videoId == source.videoId && first.catalogID == source.catalogID)
        precondition(first.album == source.album && first.duration == source.duration)
        precondition(first.isrc == source.isrc && first.isExplicit == source.isExplicit)
        precondition(first.thumbnailUrl == source.thumbnailUrl && source.title == "Sparse")
        let cached = await manager.enrichedCatalogueSelection(source)
        let requestCount = await DeezerNativeTransport.transport.count("42")
        precondition(cached == first && requestCount == 1)
        let wrong = SongItem(videoId:source.videoId,catalogID:"deezer:track:99")
        let unchanged = await manager.enrichedCatalogueSelection(wrong)
        precondition(unchanged == wrong)
        let unavailable = SongItem(videoId:"deezer:track:44",catalogID:"deezer:track:44")
        let failed = await manager.enrichedCatalogueSelection(unavailable)
        precondition(failed == unavailable)
        let retried = await manager.enrichedCatalogueSelection(unavailable)
        let failures = await DeezerNativeTransport.transport.count("44")
        precondition(retried.title == "Verified" && failures == 2)
        // QUEUE_CONTEXT_TEST
        print("R8_CATALOGUE_EVIDENCE_PASS shared=1 cached=1 identity=preserved atomicCredits=2 failureRetry=2")
    }
}
'''
if queue_context:
    test = test.replace('        // QUEUE_CONTEXT_TEST', r'''
        // Two distinct pending requests represent the upcoming row plus an
        // independent screen/radio request. The native admission owner is real.
        let catalogue = DeezerNativeTransport.sharedCatalogue!
        let transport = DeezerNativeTransport.transport
        let firstBlocker = Task { try await catalogue.detail(.track,id:51) }
        let secondBlocker = Task { try await catalogue.detail(.track,id:52) }
        for _ in 0..<200 {
            let a = await transport.isBlocked("51")
            let b = await transport.isBlocked("52")
            if a && b { break }
            try! await Task.sleep(for:.milliseconds(10))
        }
        let aBlocked = await transport.isBlocked("51")
        let bBlocked = await transport.isBlocked("52")
        precondition(aBlocked && bBlocked)
        let queueTrack = SongItem(videoId:"deezer:track:53",catalogID:"deezer:track:53")
        let starved = await manager.enrichedCatalogueSelection(queueTrack)
        let requestsWhileBusy = await transport.count("53")
        precondition(starved == queueTrack && requestsWhileBusy == 0)
        await transport.release("51")
        await transport.release("52")
        _ = try! await firstBlocker.value
        _ = try! await secondBlocker.value
        // Same selected recording with no competing tasks: exact credits arrive.
        let isolated = await manager.enrichedCatalogueSelection(queueTrack)
        let isolatedRequests = await transport.count("53")
        precondition(isolated.artists.map(\.name) == ["Primary","A & B"] && isolatedRequests == 1)
        // Negative control: one upcoming alone leaves one admission slot.
        let oneBlocker = Task { try await catalogue.detail(.track,id:54) }
        for _ in 0..<200 {
            if await transport.isBlocked("54") { break }
            try! await Task.sleep(for:.milliseconds(10))
        }
        let oneBlocked = await transport.isBlocked("54")
        precondition(oneBlocked)
        let oneUpcoming = SongItem(videoId:"deezer:track:55",catalogID:"deezer:track:55")
        let stillEnriched = await manager.enrichedCatalogueSelection(oneUpcoming)
        let oneUpcomingRequests = await transport.count("55")
        precondition(stillEnriched.artists.count == 2 && oneUpcomingRequests == 1)
        await transport.release("54")
        _ = try! await oneBlocker.value
        print("R8_QUEUE_CONTEXT_PASS twoBusy=rawMetadata requestsWhileBusy=0 isolatedCredits=2 oneBusyCredits=2 productionAdmission=true fixtureOnly=true")
''')
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp)
    swift = path / "Enrichment.swift"
    swift.write_text(harness + methods + test + registry)
    files = ["Apollo/Catalog/CatalogModels.swift","Apollo/Catalog/CatalogProvider.swift","Apollo/Catalog/Deezer/DeezerCatalogueCore.swift","Apollo/Catalog/Deezer/DeezerAdvancedSearch.swift","Apollo/Catalog/Deezer/DeezerDiscovery.swift","Apollo/Catalog/Deezer/DeezerApolloSearchAdapter.swift","Apollo/Catalog/Deezer/DeezerRecordingEvidence.swift","Apollo/Catalog/CatalogueCarrierMatching.swift","Apollo/Core/MusicSources/MusicCatalog.swift","Apollo/Core/Metadata/TextMatch.swift","Apollo/Core/Metadata/MusicVersionPolicy.swift"]
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", "-parse-as-library", *files, str(swift), "-o", str(path/"lab")], check=True)
    subprocess.run([str(path/"lab")], check=True)
