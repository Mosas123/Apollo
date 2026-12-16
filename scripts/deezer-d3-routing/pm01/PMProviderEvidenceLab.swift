import Foundation

// Metadata-only audit. Never call stream resolution or use provider media URLs.
// Live input files are temporary public responses; fixtures deliberately omit links.
@main struct PMProviderEvidenceLab {
    enum Failure: Error { case invalid, missing }
    struct JioEvidence: Decodable {
        let results: [Row]
        struct Row: Decodable {
            let id, title: String?
            let artist, album: String?
            let more_info: More?
        }
        struct More: Decodable {
            let artistMap: CreditMap?
            let isrc: String?
        }
        struct CreditMap: Decodable {
            let primary_artists: [Credit]?
        }
        struct Credit: Decodable { let name: String? }
    }
    static func require(_ condition: Bool) throws {
        if !condition { throw Failure.invalid }
    }
    static func deezer(_ bytes: Data, id: Int64) throws -> DeezerRecordingEvidence {
        let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self, data: bytes, expectedID: id)
        return try DeezerRecordingEvidence(detail: detail, expectedID: id)
    }
    static func jio(_ bytes: Data) async throws -> (raw: JioEvidence, parsed: [MusicCatalogTrack]) {
        guard bytes.count <= 2_000_000,
              let root = try JSONSerialization.jsonObject(with: bytes) as? [String:Any],
              let results = root["results"] as? [[String:Any]], results.count <= 10 else { throw Failure.invalid }
        let raw = try JSONDecoder().decode(JioEvidence.self, from: bytes)
        // Feed the real search parser only an allowlist of metadata fields.
        // Exclude encrypted_media_url, image URLs and all other carrier data.
        let safe = results.map { row -> [String:Any] in
            var copy = row.filter { ["id","title","artist","album"].contains($0.key) }
            let more = row["more_info"] as? [String:Any] ?? [:]
            copy["more_info"] = more.filter { ["artistMap","duration","isrc"].contains($0.key) }
            return copy
        }
        let data = try JSONSerialization.data(withJSONObject:["results":safe])
        let client = JioSaavnClient(transport: { request in
            guard let url = request.url, url.host == "www.jiosaavn.com" else { throw Failure.invalid }
            return (data,URLResponse(url:url,mimeType:"application/json",expectedContentLength:data.count,textEncodingName:nil))
        })
        return (raw,try await client.search(query:"metadata fixture",limit:10))
    }
    static func offline() async throws {
        let fixture = Data("""
        {"id":123,"title":"Example","title_version":"Original Mix","artist":{"id":1,"name":"Band"},
        "album":{"id":2,"title":"Release"},"duration":201,"isrc":"USAAA2600001",
        "contributors":[{"id":1,"name":"Band","role":"Main"},{"id":3,"name":"Singer","role":"Featured"},
        {"id":4,"name":"Writer","role":"Writer"}]}
        """.utf8)
        let evidence = try deezer(fixture,id:123)
        try require(evidence.performers.map(\.name) == ["Band","Singer"])
        try require(evidence.contributors?.count == 3)
        try require(evidence.isrc == "USAAA2600001" && evidence.durationSeconds == 201)
        try require(evidence.album?.title == "Release" && evidence.explicit == nil)
        try require(evidence.matchingTitle.contains("Original Mix"))
        do { _ = try deezer(fixture,id:124); throw Failure.missing }
        catch DeezerDetailError.identityMismatch {}
        let jioFixture = Data("""
        {"results":[{"id":"fixture","title":"A &amp; B","artist":"fallback","album":"Release",
        "more_info":{"duration":"201","isrc":"USAAA2600001","artistMap":{"primary_artists":[{"name":"Band"},{"name":"Singer"}]}}}]}
        """.utf8)
        let report = try await jio(jioFixture)
        try require(report.raw.results[0].album == "Release")
        try require(report.raw.results[0].more_info?.isrc == "USAAA2600001")
        try require(report.parsed.count == 1 && report.parsed[0].artist == "Band, Singer")
        try require(report.parsed[0].title == "A &amp; B")
        // PM08 repairs the previously observed evidence loss on the diagnostic branch.
        try require(report.parsed[0].isrc == "USAAA2600001" && report.parsed[0].jioMetadata?.album == "Release")
        print("PM06_PROVIDER_OFFLINE_PASS checks=11 deezerActual=true jioActual=true playback=false")
    }
    static func live(_ directory: URL) async {
        for id: Int64 in [3818963601,42192641,4762499,16244795] {
            guard let bytes = try? Data(contentsOf:directory.appendingPathComponent("deezer-\(id).json")) else {
                print("PM06_DEEZER id=\(id) unavailable"); continue
            }
            do {
                let e = try deezer(bytes,id:id)
                print("PM06_DEEZER id=\(id) validated=true credits=\(e.performers.count) rawCredits=\(e.contributors?.count ?? 0) album=\(e.album != nil) isrc=\(e.isrc != nil) duration=\(e.durationSeconds != nil) explicit=\(e.explicit != nil)")
            } catch DeezerDetailError.api(let code) {
                print("PM06_DEEZER id=\(id) api_error=\(code ?? -1)")
            } catch {
                print("PM06_DEEZER id=\(id) invalid_metadata")
            }
        }
        for sample in ["dracula","fania","celia"] {
            guard let bytes = try? Data(contentsOf:directory.appendingPathComponent("jio-\(sample).json")) else {
                print("PM06_JIO sample=\(sample) unavailable"); continue
            }
            do {
                let (raw,parsed) = try await jio(bytes)
                let albums = raw.results.filter { !($0.album ?? "").isEmpty }.count
                let codes = raw.results.filter { !($0.more_info?.isrc ?? "").isEmpty }.count
                let multi = raw.results.filter { ($0.more_info?.artistMap?.primary_artists?.count ?? 0) > 1 }.count
                print("PM06_JIO sample=\(sample) rows=\(raw.results.count) parsed=\(parsed.count) rawAlbum=\(albums) rawISRC=\(codes) rawMultiCredits=\(multi) parsedISRC=\(parsed.filter{$0.isrc != nil}.count)")
            } catch {
                print("PM06_JIO sample=\(sample) invalid_metadata")
            }
        }
        print("PM06_LIVE_FINISHED metadata_only=true noPlayback=true")
    }
    static func main() async throws {
        try await offline()
        if CommandLine.arguments.count == 2 {
            await live(URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true))
        }
    }
}
