import Foundation

enum RadioLabError: Error { case assertion(String) }
func check(_ value: Bool, _ message: String) throws {
    guard value else { throw RadioLabError.assertion(message) }
}
actor Recorder {
    private(set) var urls: [String] = []
    func record(_ r: URLRequest) { urls.append(r.url?.absoluteString ?? "") }
}
func payload(_ body: String, status: Int = 200) -> DeezerHTTPPayload {
    DeezerHTTPPayload(status: status, mimeType: "application/json", body: Data(body.utf8))
}
let radio = #"{"data":[{"id":9,"title":"First","artist":{"id":2,"name":"Guest"}},{"id":1,"title":"Second","duration":120,"readable":false},{"id":9,"title":"First"}]}"#
let stations = #"{"data":[{"id":7,"title":"Rock","picture_xl":"https://example.invalid/r.jpg"},{"id":8,"title":"Pop"}],"total":2}"#
let station = #"{"id":7,"title":"Rock","description":"Station","picture_big":"https://example.invalid/b.jpg"}"#
@main struct RadioLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    static func main() async {
        do {
            try await test("fixed radio routes and first page policy") {
                let w = try DeezerPageWindow(limit: 5)
                for (route,path,query) in [(DeezerDiscoveryRoute.artistRadio(id: 42),"/artist/42/radio","limit=5" as String?),(.genreRadios(id: 7),"/genre/7/radios",nil),(.station(id: 7),"/radio/7",nil),(.stationTracks(id: 7),"/radio/7/tracks",nil)] {
                    let r = try route.request(window: w)
                    try check(r.url?.host == "api.deezer.com" && r.url?.path == path && r.url?.query == query && !r.httpShouldHandleCookies, "route")
                }
            }
            try await test("invalid IDs and offsets never hit transport") {
                let c = DeezerUnifiedCatalogue { _ in throw RadioLabError.assertion("unexpected exchange") }
                for r in [DeezerDiscoveryRoute.artistRadio(id: 0),.genreRadios(id: -1),.station(id: 0),.stationTracks(id: -1)] {
                    do { _ = try await c.discover(r, window: DeezerPageWindow()); throw RadioLabError.assertion("id") }
                    catch DeezerRouteError.invalidID {}
                }
                for r in [DeezerDiscoveryRoute.artistRadio(id: 42),.genreRadios(id: 7),.station(id: 7),.stationTracks(id: 7)] {
                    do { _ = try await c.discover(r, window: DeezerPageWindow(offset: 1)); throw RadioLabError.assertion("offset") }
                    catch DeezerRouteError.invalidOffset {}
                }
            }
            try await test("artist radio preserves candidates including sparse rows") {
                let c = DeezerUnifiedCatalogue { _ in payload(radio) }
                guard case .radioTracks(let p) = try await c.discover(.artistRadio(id: 42), window: DeezerPageWindow(limit: 3)) else { throw RadioLabError.assertion("type") }
                try check(p.seed == .artist(42) && p.items.map(\.id) == [9,1,9] && p.items[0].artist?.id == 2 && p.items[1].artist == nil && p.items[1].readable == false, "candidates")
            }
            try await test("genre stations and exact station detail") {
                let c = DeezerUnifiedCatalogue { r in payload(r.url?.path == "/genre/7/radios" ? stations : station) }
                guard case .stations(let p) = try await c.discover(.genreRadios(id: 7), window: DeezerPageWindow(limit: 1)),
                      case .station(let s) = try await c.discover(.station(id: 7), window: DeezerPageWindow()) else { throw RadioLabError.assertion("types") }
                try check(p.items.map(\.id) == [7,8] && p.nextOffset == nil && s.description == "Station" && s.pictureBig != nil, "metadata")
                do { _ = try await c.discover(.station(id: 8), window: DeezerPageWindow()); throw RadioLabError.assertion("wrong ID") }
                catch DeezerDetailError.identityMismatch {}
            }
            try await test("station tracks and candidate bounds") {
                let c = DeezerUnifiedCatalogue { _ in payload(radio) }
                guard case .radioTracks(let p) = try await c.discover(.stationTracks(id: 7), window: DeezerPageWindow(limit: 1)) else { throw RadioLabError.assertion("type") }
                try check(p.seed == .station(7) && p.items.count == 3, "station not paginated")
                do { _ = try await c.discover(.artistRadio(id: 42), window: DeezerPageWindow(limit: 2)); throw RadioLabError.assertion("limit") }
                catch DeezerRouteError.invalidPageCount {}
            }
            try await test("name resolution rejects first-result fallback and ambiguity") {
                let exact = DeezerUnifiedCatalogue { _ in payload(#"{"data":[{"id":99,"name":"Wrong"},{"id":42,"name":"Björk"}],"total":2}"#) }
                let match = try await exact.resolveRadioArtist(name: " BJÖRK ", window: DeezerPageWindow(limit: 5))
                try check(match == 42, "exact")
                let none = try await exact.resolveRadioArtist(name: "Another", window: DeezerPageWindow(limit: 5))
                try check(none == nil, "no fallback")
                let ambiguous = DeezerUnifiedCatalogue { _ in payload(#"{"data":[{"id":42,"name":"Same"},{"id":43,"name":"same"}],"total":2}"#) }
                let a = try await ambiguous.resolveRadioArtist(name: "Same", window: DeezerPageWindow(limit: 5))
                try check(a == nil, "ambiguous")
                let truncated = DeezerUnifiedCatalogue { _ in payload(#"{"data":[{"id":42,"name":"Same"}],"total":3}"#) }
                let t = try await truncated.resolveRadioArtist(name: "Same", window: DeezerPageWindow(limit: 1))
                try check(t == nil, "truncated")
            }
            try await test("shared cache separates artist, station and related routes") {
                let rec = Recorder()
                let c = DeezerUnifiedCatalogue { r in
                    await rec.record(r)
                    return payload(r.url?.lastPathComponent == "related" ? #"{"data":[{"id":2,"name":"Related"}]}"# : radio)
                }
                for _ in 0..<2 {
                    _ = try await c.discover(.artistRadio(id: 7), window: DeezerPageWindow(limit: 3))
                    _ = try await c.discover(.stationTracks(id: 7), window: DeezerPageWindow(limit: 1))
                    _ = try await c.discover(.artistRelated(id: 7), window: DeezerPageWindow())
                }
                let urls = await rec.urls
                try check(urls.count == 3 && Set(urls).count == 3, "cache")
            }
            try await test("API denial, invalid rows and error cache") {
                let rec = Recorder()
                let c = DeezerUnifiedCatalogue { r in await rec.record(r); return payload(#"{"error":{"code":800}}"#) }
                for _ in 0..<2 {
                    do { _ = try await c.discover(.artistRadio(id: 7), window: DeezerPageWindow()); throw RadioLabError.assertion("api") }
                    catch DeezerCatalogPageError.api(code: 800) {}
                }
                let urls = await rec.urls
                try check(urls.count == 2, "error cache")
                let denied = DeezerUnifiedCatalogue { _ in payload("{}", status: 403) }
                do { _ = try await denied.discover(.stationTracks(id: 7), window: DeezerPageWindow()); throw RadioLabError.assertion("403") }
                catch DeezerHTTPError.http(403) {}
                let bad = DeezerUnifiedCatalogue { _ in payload(#"{"data":[{"id":0,"title":"Bad"}]}"#) }
                do { _ = try await bad.discover(.artistRadio(id: 7), window: DeezerPageWindow()); throw RadioLabError.assertion("row") }
                catch DeezerDetailError.invalidEntity {}
            }
            print("D2.5 PASS: 8/8 cases")
        } catch {
            print("D2.5 FAIL: \(error)")
            exit(1)
        }
    }
}
