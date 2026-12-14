import Foundation

enum DiscoveryLabError: Error { case assertion(String) }
func check(_ value: Bool, _ message: String) throws {
    guard value else { throw DiscoveryLabError.assertion(message) }
}
actor Recorder {
    private(set) var urls: [String] = []
    func record(_ r: URLRequest) { urls.append(r.url?.absoluteString ?? "") }
}
func payload(_ body: String, status: Int = 200) -> DeezerHTTPPayload {
    DeezerHTTPPayload(status: status, mimeType: "application/json", body: Data(body.utf8))
}
let tracks = #"{"data":[{"id":9,"title":"First","artist":{"id":2,"name":"Artist"}},{"id":1,"title":"Second","artist":{"id":2,"name":"Artist"}}],"total":5,"next":"https://example.invalid/next"}"#
let albums = #"{"data":[{"id":7,"title":"Album"}],"total":1}"#
let artists = #"{"data":[{"id":2,"name":"Artist"}]}"#
let playlists = #"{"data":[{"id":4,"title":"Playlist","public":true}]}"#
let editorials = #"{"data":[{"id":0,"name":"All"},{"id":12,"name":"Genre"}]}"#

@main struct DiscoveryLab {
    @MainActor static func test(_ name: String, _ run: @MainActor () async throws -> Void) async throws {
        try await run()
        print("PASS \(name)")
    }
    static func main() async {
        do {
            try await test("fixed routes and bounded pagination") {
                let w = try DeezerPageWindow(offset: 2, limit: 5)
                for kind in DeezerSearchKind.allCases {
                    let r = try DeezerDiscoveryRoute.chart(genreID: 0, kind: kind).request(window: w)
                    try check(r.url?.path == "/chart/0/\(kind.rawValue)s" && r.url?.host == "api.deezer.com", "chart")
                    try check(r.url?.query == "limit=5&index=2" && r.httpMethod == "GET" && !r.httpShouldHandleCookies, "request")
                }
                for (route, path) in [(DeezerDiscoveryRoute.editorials,"/editorial"),(.editorialSelection(id: 12),"/editorial/12/selection"),(.editorialReleases(id: 12),"/editorial/12/releases")] {
                    let r = try route.request(window: w)
                    try check(r.url?.path == path, "editorial")
                }
                let aggregate = try DeezerDiscoveryRoute.editorialChart(id: 12).request(window: DeezerPageWindow())
                try check(aggregate.url?.path == "/editorial/12/charts" && aggregate.url?.query == nil, "aggregate")
            }
            try await test("invalid scopes rejected before transport") {
                let c = DeezerUnifiedCatalogue { _ in throw DiscoveryLabError.assertion("unexpected exchange") }
                for route in [DeezerDiscoveryRoute.chart(genreID: -1, kind: .track), .editorialSelection(id: -1), .editorialReleases(id: -1), .editorialChart(id: -1)] {
                    do { _ = try await c.discover(route, window: DeezerPageWindow()); throw DiscoveryLabError.assertion("accepted") }
                    catch DeezerRouteError.invalidID {}
                }
                do { _ = try await c.discover(.editorialChart(id: 0), window: DeezerPageWindow(offset: 1)); throw DiscoveryLabError.assertion("accepted") }
                catch DeezerRouteError.invalidOffset {}
            }
            try await test("typed charts preserve server order and ignore next URL") {
                let recorder = Recorder()
                let c = DeezerUnifiedCatalogue { r in
                    await recorder.record(r)
                    switch r.url?.lastPathComponent {
                    case "tracks": return payload(tracks)
                    case "albums": return payload(albums)
                    case "artists": return payload(artists)
                    case "playlists": return payload(playlists)
                    default: throw DiscoveryLabError.assertion("route")
                    }
                }
                let w = try DeezerPageWindow(limit: 2)
                guard case .tracks(let t) = try await c.discover(.chart(genreID: 0, kind: .track), window: w),
                      case .albums(let a) = try await c.discover(.chart(genreID: 0, kind: .album), window: w),
                      case .artists(let r) = try await c.discover(.chart(genreID: 0, kind: .artist), window: w),
                      case .playlists(let p) = try await c.discover(.chart(genreID: 0, kind: .playlist), window: w) else { throw DiscoveryLabError.assertion("types") }
                try check(t.items.map(\.id) == [9,1] && t.nextOffset == 2 && a.items.first?.id == 7 && r.items.first?.id == 2 && p.items.first?.id == 4, "order")
                let urls = await recorder.urls
                try check(urls.count == 4 && urls.allSatisfy { $0.hasPrefix("https://api.deezer.com/") }, "no follow")
            }
            try await test("editorial directory, selection and releases") {
                let c = DeezerUnifiedCatalogue { r in payload(r.url?.path == "/editorial" ? editorials : albums) }
                let w = try DeezerPageWindow(limit: 5)
                guard case .editorials(let e) = try await c.discover(.editorials, window: w),
                      case .albums(let s) = try await c.discover(.editorialSelection(id: 12), window: w),
                      case .albums(let a) = try await c.discover(.editorialReleases(id: 12), window: w) else { throw DiscoveryLabError.assertion("types") }
                try check(e.items.map(\.id) == [0,12] && s.items.first?.id == 7 && a.items.first?.id == 7, "editorial")
            }
            try await test("aggregate editorial charts preserve all four sections") {
                let c = DeezerUnifiedCatalogue { _ in payload("{\"tracks\":\(tracks),\"albums\":\(albums),\"artists\":\(artists),\"playlists\":\(playlists)}") }
                guard case .editorialChart(let chart) = try await c.discover(.editorialChart(id: 12), window: DeezerPageWindow()) else { throw DiscoveryLabError.assertion("type") }
                try check(chart.tracks.map(\.id) == [9,1] && chart.albums.count == 1 && chart.artists.count == 1 && chart.playlists.count == 1 && !chart.isEmpty, "aggregate")
            }
            try await test("cache keys separate scopes, routes and offsets") {
                let rec = Recorder()
                let c = DeezerUnifiedCatalogue { r in await rec.record(r); return payload(albums) }
                let w = try DeezerPageWindow(limit: 2)
                for _ in 0..<2 {
                    _ = try await c.discover(.chart(genreID: 0, kind: .album), window: w)
                    _ = try await c.discover(.chart(genreID: 12, kind: .album), window: w)
                    _ = try await c.discover(.editorialSelection(id: 12), window: w)
                    _ = try await c.discover(.editorialReleases(id: 12), window: w)
                    _ = try await c.discover(.editorialReleases(id: 12), window: DeezerPageWindow(offset: 1, limit: 2))
                    _ = try await c.search(.album, query: "Album", window: w)
                }
                let urls = await rec.urls
                try check(urls.count == 6 && Set(urls).count == 6, "cache")
            }
            try await test("malformed and API failures are not cached") {
                let rec = Recorder()
                let c = DeezerUnifiedCatalogue { r in await rec.record(r); return payload(#"{"error":{"code":800}}"#) }
                for _ in 0..<2 {
                    do { _ = try await c.discover(.editorialChart(id: 0), window: DeezerPageWindow()); throw DiscoveryLabError.assertion("accepted") }
                    catch DeezerCatalogPageError.api(code: 800) {}
                }
                let urls = await rec.urls
                try check(urls.count == 2, "failed cache")
                let malformed = DeezerUnifiedCatalogue { _ in payload(#"{"tracks":{"data":[]}}"#) }
                do { _ = try await malformed.discover(.editorialChart(id: 0), window: DeezerPageWindow()); throw DiscoveryLabError.assertion("missing sections") }
                catch DeezerCatalogPageError.malformed {}
            }
            try await test("HTTP denial and oversized response fail closed") {
                let c = DeezerUnifiedCatalogue { _ in payload("{}", status: 403) }
                do { _ = try await c.discover(.editorials, window: DeezerPageWindow()); throw DiscoveryLabError.assertion("403") }
                catch DeezerHTTPError.http(403) {}
                let big = DeezerUnifiedCatalogue { _ in payload(String(repeating: "x", count: 2_000_001)) }
                do { _ = try await big.discover(.editorials, window: DeezerPageWindow()); throw DiscoveryLabError.assertion("size") }
                catch DeezerHTTPError.oversized {}
            }
            print("D2.2 PASS: 8/8 cases")
        } catch {
            print("D2.2 FAIL: \(error)")
            exit(1)
        }
    }
}
