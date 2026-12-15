import Foundation

enum EvidenceLabError: Error { case assertion(String) }
func check(_ value: Bool, _ message: String) throws {
    guard value else { throw EvidenceLabError.assertion(message) }
}
func parse(_ json: String, id: Int64 = 9) throws -> DeezerTrackDetail {
    try DeezerDetailParser.parse(DeezerTrackDetail.self, data: Data(json.utf8), expectedID: id)
}
// Synthetic test inspired by the reported JACKBOYS collaboration problem.
// Credit roles here are fixtures, not a factual claim about the real song.
let collaboration = #"{"id":9,"title":"GANG GANG","isrc":"USSM12503074","duration":240,"explicit_lyrics":true,"readable":false,"artist":{"id":2,"name":"JACKBOYS"},"album":{"id":7,"title":"JACKBOYS","cover_xl":"https://example.invalid/art.jpg"},"contributors":[{"id":2,"name":"JACKBOYS","role":"Main"},{"id":3,"name":"Sheck Wes","role":"Featured"},{"id":4,"name":"Travis Scott","role":"Main"},{"id":5,"name":"Producer","role":"Producer"},{"id":6,"name":"Unknown"}]}"#
actor Recorder {
    private(set) var count = 0
    func hit() { count += 1 }
}
@main struct RecordingEvidenceLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    static func main() async {
        do {
            try await test("complete selected recording evidence and credit roles") {
                let e = try DeezerRecordingEvidence(detail: parse(collaboration), expectedID: 9)
                try check(e.catalogueID == "deezer:track:9" && e.isrc == "USSM12503074" && e.durationSeconds == 240, "identity")
                try check(e.performers.map(\.name) == ["JACKBOYS","Sheck Wes","Travis Scott"] && e.contributors?.count == 5, "credits")
                try check(e.explicit == true && e.readable == false && e.album?.id == "deezer:album:7", "metadata")
            }
            try await test("actual UI projection retains catalogue and collaborative identity") {
                let e = try DeezerRecordingEvidence(detail: parse(collaboration), expectedID: 9)
                let s = try DeezerCatalogueUIMapper.song(from: e.catalogueTrack)
                try check(s.catalogID == e.catalogueID && s.videoId == e.catalogueID && s.isrc == e.isrc && s.duration == 240, "projection")
                try check(s.artists.map(\.name) == ["JACKBOYS","Sheck Wes","Travis Scott"] && s.albumId == "deezer:album:7" && s.recordingPreference == .albumAudio, "projection credits")
                let request = e.carrierRequest
                let featured = CatalogueCarrierCandidate(playbackID:"abcdefghijk",
                    title:request.title, performers:["Sheck Wes - Topic"], album:request.album,
                    durationSeconds:request.durationSeconds, isrc:request.isrc,
                    explicit:request.explicit, kind:.studioAudio)
                guard case .success(let accepted) = CatalogueCarrierMatching.evaluate(request, featured) else {
                    throw EvidenceLabError.assertion("verified featured performer")
                }
                try check(!accepted.matchedPrimary && accepted.catalogueID == e.catalogueID, "secondary credit retains identity")
                let producer = CatalogueCarrierCandidate(playbackID:"abcdefghijk",
                    title:request.title, performers:["Producer"], album:request.album,
                    durationSeconds:request.durationSeconds, isrc:request.isrc,
                    explicit:request.explicit, kind:.studioAudio)
                guard case .failure(.performerMismatch) = CatalogueCarrierMatching.evaluate(request, producer) else {
                    throw EvidenceLabError.assertion("nonperformer must be rejected")
                }
            }
            try await test("atomic band names are not split into performers") {
                let t = try parse(#"{"id":9,"title":"Song","artist":{"id":2,"name":"Earth, Wind & Fire"},"contributors":[{"id":3,"name":"Guest","role":"Featured"},{"id":3,"name":"Guest","role":"Main"}]}"#)
                let e = try DeezerRecordingEvidence(detail: t, expectedID: 9)
                try check(e.performers.map(\.name) == ["Earth, Wind & Fire","Guest"], "atomic credits")
                let partialName = CatalogueCarrierCandidate(playbackID:"abcdefghijk",
                    title:e.matchingTitle, performers:["Earth"], album:nil,
                    durationSeconds:nil, isrc:nil, explicit:nil, kind:.studioAudio)
                guard case .failure(.performerMismatch) = CatalogueCarrierMatching.evaluate(e.carrierRequest, partialName) else {
                    throw EvidenceLabError.assertion("atomic band credit must not be split")
                }
            }
            try await test("version metadata enters existing recording checks") {
                let t = try parse(#"{"id":9,"title":"Song","title_version":"Live","artist":{"id":2,"name":"Artist"}}"#)
                let e = try DeezerRecordingEvidence(detail: t, expectedID: 9)
                try check(e.rawTitle == "Song" && e.titleVersion == "Live" && e.matchingTitle == "Song (Live)", "version")
                try check(!TextMatch.sameRecordingVersion(e.matchingTitle, "Song"), "live not studio")
                try check(TextMatch.sameRecordingVersion(e.matchingTitle, "Song (Live)"), "live")
                let duplicate = try parse(#"{"id":9,"title":"Song (Live)","title_version":"Live","artist":{"id":2,"name":"Artist"}}"#)
                try check(try DeezerRecordingEvidence(detail: duplicate, expectedID: 9).matchingTitle == "Song (Live)", "no double label")
            }
            try await test("unknown flags are distinct from false before UI projection") {
                let missing = try parse(#"{"id":9,"title":"Say It Ain't So","artist":{"id":2,"name":"Weezer"}}"#)
                let e = try DeezerRecordingEvidence(detail: missing, expectedID: 9)
                try check(e.explicit == nil && e.readable == nil && e.durationSeconds == nil && e.isrc == nil && e.contributors == nil, "unknown")
                try check(e.catalogueTrack.durationMS == 0 && e.catalogueTrack.isExplicit, "existing conservative UI convention")
                let clean = try parse(#"{"id":9,"title":"Song","title_version":"Clean","explicit_lyrics":false,"artist":{"id":2,"name":"Artist"}}"#)
                let c = try DeezerRecordingEvidence(detail: clean, expectedID: 9)
                try check(c.explicit == false && MusicVersionPolicy.isCompatible(candidateTitle: c.matchingTitle, requestedExplicit: false) && !MusicVersionPolicy.isCompatible(candidateTitle: c.matchingTitle, requestedExplicit: true), "clean")
            }
            try await test("wrong selection and invalid ISRC rejected or absent") {
                let t = try parse(#"{"id":9,"title":"Song","isrc":"bad","artist":{"id":2,"name":"Artist"}}"#)
                do { _ = try DeezerRecordingEvidence(detail: t, expectedID: 10); throw EvidenceLabError.assertion("wrong ID") }
                catch DeezerDetailError.identityMismatch {}
                let e = try DeezerRecordingEvidence(detail: t, expectedID: 9)
                try check(e.isrc == nil, "invalid code")
            }
            try await test("lazy selected detail shares cache without audio/alternative requests") {
                let rec = Recorder()
                let client = DeezerUnifiedCatalogue { request in
                    await rec.hit()
                    guard request.url?.path == "/track/9" else { throw EvidenceLabError.assertion("unexpected route") }
                    return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(collaboration.utf8))
                }
                let loader = DeezerRecordingEvidenceLoader(catalogue: client)
                for _ in 0..<2 {
                    let e = try await loader.load(trackID: 9)
                    try check(e.performers.count == 3 && e.catalogueID == "deezer:track:9", "enriched")
                }
                let count = await rec.count
                try check(count == 1, "cache")
            }
            try await test("detail errors remain errors, not fake playable rows") {
                let c = DeezerUnifiedCatalogue { _ in DeezerHTTPPayload(status: 403, mimeType: "application/json", body: Data("{}".utf8)) }
                let loader = DeezerRecordingEvidenceLoader(catalogue: c)
                do { _ = try await loader.load(trackID: 9); throw EvidenceLabError.assertion("403") }
                catch DeezerHTTPError.http(403) {}
            }
            print("D3.1 PASS: 8/8 cases")
        } catch {
            print("D3.1 FAIL: \(error)")
            exit(1)
        }
    }
}
