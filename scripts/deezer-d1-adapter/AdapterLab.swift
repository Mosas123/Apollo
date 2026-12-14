import Foundation

enum AdapterLabError: Error { case assertion(String) }
func check(_ value: Bool, _ message: String) throws {
    guard value else { throw AdapterLabError.assertion(message) }
}
actor Recorder {
    private(set) var paths: [String] = []
    func record(_ request: URLRequest) { paths.append(request.url?.path ?? "") }
}
func fixture(_ request: URLRequest) throws -> DeezerHTTPPayload {
    let body: String
    switch request.url?.path {
    case "/search/track": body = #"{"data":[{"id":3457399831,"title":"DUMBO","isrc":"ussm12503074","duration":238,"explicit_lyrics":true,"artist":{"id":4495513,"name":"Travis Scott"},"album":{"id":787248701,"title":"JACKBOYS 2","cover_xl":"https://example.invalid/cover.jpg"}}]}"#
    case "/search/album": body = #"{"data":[{"id":787248701,"title":"JACKBOYS 2","artist":{"id":4495513,"name":"Travis Scott"}}]}"#
    case "/search/artist": body = #"{"data":[{"id":4495513,"name":"Travis Scott"}]}"#
    case "/search/playlist": body = #"{"data":[{"id":2,"title":"Public mix","public":true,"creator":{"name":"Curator"}},{"id":3,"title":"Private mix","public":false}]}"#
    default: throw AdapterLabError.assertion("unexpected route")
    }
    return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(body.utf8))
}

@main struct AdapterLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    static func main() async {
        do {
            try await test("Apollo protocol and four music sections") {
                let recorder = Recorder()
                let client = DeezerUnifiedCatalogue { request in
                    await recorder.record(request)
                    return try fixture(request)
                }
                let adapter: any CatalogSearching = DeezerApolloSearchAdapter(client: client)
                let r = try await adapter.search("JACKBOYS", limit: 5)
                try check(adapter.source.rawValue == "deezer", "source")
                try check(r.tracks.count == 1 && r.albums.count == 1 && r.artists.count == 1 && r.playlists.count == 1, "sections")
                try check(r.podcasts.isEmpty && r.episodes.isEmpty && r.audiobooks.isEmpty && !r.isEmpty, "music only")
                let paths = await recorder.paths
                try check(paths == ["/search/track","/search/album","/search/artist","/search/playlist"], "serial routes")
            }
            try await test("track identity and metadata survive mapping") {
                let adapter = DeezerApolloSearchAdapter(client: DeezerUnifiedCatalogue(exchange: fixture))
                let r = try await adapter.search("JACKBOYS", limit: 5)
                guard let t = r.tracks.first else { throw AdapterLabError.assertion("track") }
                try check(t.id == "deezer:track:3457399831" && t.source == .deezer && t.durationMS == 238000 && t.isrc == "USSM12503074" && t.isExplicit, "identity")
                try check(t.artists.first?.id == "deezer:artist:4495513" && t.album?.id == "deezer:album:787248701" && t.artworkURL?.host == "example.invalid" && t.externalURL == nil, "metadata")
                try check(r.albums.first?.id == t.album?.id && r.artists.first?.id == t.artists.first?.id && r.playlists.first?.owner == "Curator", "consistent references")
            }
            try await test("unknown metadata conservative mapping") {
                let p = try DeezerTrackParser.parse(Data(#"{"data":[{"id":1,"title":"T","artist":{"id":2,"name":"A"},"isrc":"bad"}]}"#.utf8))
                let t = DeezerApolloMapper.track(p.tracks[0])
                try check(t.durationMS == 0 && t.isExplicit && t.isrc == nil && t.album == nil, "unknown")
            }
            try await test("ISRC syntax and normalization") {
                try check(DeezerApolloMapper.normalizedISRC(" ussm12503074 ") == "USSM12503074", "valid")
                for invalid in ["", "US-SM1-25-03074", "USSM1250307X", "123456789012", "USSM12503074X"] {
                    try check(DeezerApolloMapper.normalizedISRC(invalid) == nil, "invalid")
                }
            }
            try await test("artwork URL policy") {
                for invalid in ["http://example.invalid/a","file:///tmp/a","https://user:pass@example.invalid/a","/relative"] {
                    try check(DeezerApolloMapper.artwork(invalid) == nil, "invalid")
                }
                try check(DeezerApolloMapper.artwork("https://example.invalid/a") != nil, "valid")
            }
            try await test("warm unified cache reuses all sections") {
                let recorder = Recorder()
                let a = DeezerApolloSearchAdapter(client: DeezerUnifiedCatalogue { r in
                    await recorder.record(r)
                    return try fixture(r)
                })
                _ = try await a.search("x", limit: 5)
                _ = try await a.search(" x ", limit: 5)
                let paths = await recorder.paths
                try check(paths.count == 4, "cache")
            }
            try await test("failure stops subsequent sections") {
                let recorder = Recorder()
                let a = DeezerApolloSearchAdapter(client: DeezerUnifiedCatalogue { r in
                    await recorder.record(r)
                    if r.url?.path == "/search/album" {
                        return DeezerHTTPPayload(status: 403, mimeType: nil, body: Data())
                    }
                    return try fixture(r)
                })
                do { _ = try await a.search("x", limit: 5); throw AdapterLabError.assertion("denial accepted") }
                catch let e as DeezerHTTPError { try check(e == .http(403), "denial") }
                let paths = await recorder.paths
                try check(paths == ["/search/track","/search/album"], "stop")
            }
            try await test("empty results and invalid limit") {
                let a = DeezerApolloSearchAdapter(client: DeezerUnifiedCatalogue { _ in
                    DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(#"{"data":[]}"#.utf8))
                })
                let r = try await a.search("x", limit: 1)
                try check(r.isEmpty, "empty")
                let b = DeezerApolloSearchAdapter(client: DeezerUnifiedCatalogue { _ in throw AdapterLabError.assertion("unexpected exchange") })
                do { _ = try await b.search("x", limit: 51); throw AdapterLabError.assertion("limit accepted") }
                catch let e as DeezerHTTPError { try check(e == .invalidLimit, "limit") }
            }
            print("D1.8 PASS: 8/8 cases")
        } catch {
            print("D1.8 FAIL: \(error)")
            exit(1)
        }
    }
}
