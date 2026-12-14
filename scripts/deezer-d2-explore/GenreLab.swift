import Foundation

enum GenreLabError: Error { case assertion(String) }
func check(_ value: Bool, _ message: String) throws {
    guard value else { throw GenreLabError.assertion(message) }
}
actor Recorder {
    private(set) var urls: [String] = []
    func record(_ r: URLRequest) { urls.append(r.url?.absoluteString ?? "") }
}
func payload(_ body: String, status: Int = 200) -> DeezerHTTPPayload {
    DeezerHTTPPayload(status: status, mimeType: "application/json", body: Data(body.utf8))
}
let genreList = #"{"data":[{"id":0,"name":"All"},{"id":132,"name":"Pop","picture_xl":"https://example.invalid/pop.jpg"},{"id":152,"name":"Rock"}],"total":3}"#
let genreDetail = #"{"id":132,"name":"Pop","picture_small":"https://example.invalid/s.jpg","picture_medium":"https://example.invalid/m.jpg","picture_big":"https://example.invalid/b.jpg","picture_xl":"https://example.invalid/x.jpg"}"#
let artistList = #"{"data":[{"id":9,"name":"Artist Nine"},{"id":2,"name":"Artist Two"}],"total":2}"#

@main struct GenreLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    static func main() async {
        do {
            try await test("genre routes are fixed and nonpaginated") {
                let w = try DeezerPageWindow(limit: 1)
                for (route,path) in [(DeezerDiscoveryRoute.genres,"/genre"),(.genre(id: 132),"/genre/132"),(.genreArtists(id: 132),"/genre/132/artists")] {
                    let req = try route.request(window: w)
                    try check(req.url?.host == "api.deezer.com" && req.url?.path == path && req.url?.query == nil, "route")
                    try check(req.httpMethod == "GET" && !req.httpShouldHandleCookies, "HTTP policy")
                }
            }
            try await test("negative and synthetic detail IDs and offsets rejected") {
                let c = DeezerUnifiedCatalogue { _ in throw GenreLabError.assertion("unexpected exchange") }
                for route in [DeezerDiscoveryRoute.genre(id: 0), .genre(id: -1), .genreArtists(id: 0), .genreArtists(id: -1)] {
                    do { _ = try await c.discover(route, window: DeezerPageWindow()); throw GenreLabError.assertion("accepted id") }
                    catch DeezerRouteError.invalidID {}
                }
                do { _ = try await c.discover(.genres, window: DeezerPageWindow(offset: 1)); throw GenreLabError.assertion("accepted offset") }
                catch DeezerRouteError.invalidOffset {}
            }
            try await test("directory preserves all-genre sentinel and order") {
                let c = DeezerUnifiedCatalogue { _ in payload(genreList) }
                guard case .genres(let page) = try await c.discover(.genres, window: DeezerPageWindow(limit: 1)) else { throw GenreLabError.assertion("type") }
                try check(page.items.map(\.id) == [0,132,152] && page.items[0].isAllGenres && page.items[1].pictureXL != nil && page.nextOffset == nil && page.total == 3, "directory")
            }
            try await test("genre detail identity and artwork sizes retained") {
                let c = DeezerUnifiedCatalogue { _ in payload(genreDetail) }
                guard case .genre(let g) = try await c.discover(.genre(id: 132), window: DeezerPageWindow()) else { throw GenreLabError.assertion("type") }
                try check(g.id == 132 && g.name == "Pop" && g.pictureSmall != nil && g.pictureMedium != nil && g.pictureBig != nil && g.pictureXL != nil, "detail")
                do { _ = try await c.discover(.genre(id: 152), window: DeezerPageWindow()); throw GenreLabError.assertion("wrong ID accepted") }
                catch DeezerDetailError.identityMismatch {}
            }
            try await test("genre artists use provider ordering, no fabricated rankings") {
                let c = DeezerUnifiedCatalogue { _ in payload(artistList) }
                guard case .artists(let page) = try await c.discover(.genreArtists(id: 132), window: DeezerPageWindow(limit: 1)) else { throw GenreLabError.assertion("type") }
                try check(page.items.map(\.id) == [9,2] && page.nextOffset == nil, "artists")
            }
            try await test("genre and editorial scopes do not conflate IDs") {
                let g = DeezerExploreScope.genre(132), e = DeezerExploreScope.editorial(132)
                try check(g != e && g.storageKey != e.storageKey, "identity")
                let w = try DeezerPageWindow()
                let genres = try g.highlights().map { try $0.request(window: w).url?.path }
                let editorial = try e.highlights().map { try $0.request(window: w).url?.path }
                try check(genres == ["/chart/132/tracks","/chart/132/albums","/chart/132/artists","/chart/132/playlists"], "genre chart routes")
                try check(editorial == ["/editorial/132/charts","/editorial/132/selection","/editorial/132/releases"], "editorial routes")
            }
            try await test("shared cache separates route and identity, canonical full lists") {
                let rec = Recorder()
                let c = DeezerUnifiedCatalogue { r in
                    await rec.record(r)
                    switch r.url?.path {
                    case "/genre": return payload(genreList)
                    case "/genre/132": return payload(genreDetail)
                    case "/genre/132/artists", "/chart/132/artists": return payload(artistList)
                    default: throw GenreLabError.assertion("unexpected route")
                    }
                }
                for limit in [2,5] {
                    let w = try DeezerPageWindow(limit: limit)
                    _ = try await c.discover(.genres, window: w)
                    _ = try await c.discover(.genre(id: 132), window: w)
                    _ = try await c.discover(.genreArtists(id: 132), window: w)
                }
                _ = try await c.discover(.chart(genreID: 132, kind: .artist), window: DeezerPageWindow(limit: 2))
                let urls = await rec.urls
                try check(urls.count == 4 && Set(urls).count == 4, "cache")
            }
            try await test("malformed duplicates incomplete and denied responses fail closed") {
                let duplicate = DeezerUnifiedCatalogue { _ in payload(#"{"data":[{"id":0,"name":"All"},{"id":0,"name":"All"}]}"#) }
                do { _ = try await duplicate.discover(.genres, window: DeezerPageWindow()); throw GenreLabError.assertion("duplicates") }
                catch DeezerCatalogPageError.duplicateID(index: 1) {}
                let incomplete = DeezerUnifiedCatalogue { _ in payload(#"{"data":[{"id":132,"name":"Pop"}],"total":2,"next":"https://example.invalid/"}"#) }
                do { _ = try await incomplete.discover(.genres, window: DeezerPageWindow()); throw GenreLabError.assertion("incomplete") }
                catch DeezerRouteError.invalidPageCount {}
                let api = DeezerUnifiedCatalogue { _ in payload(#"{"error":{"code":800}}"#) }
                do { _ = try await api.discover(.genre(id: 132), window: DeezerPageWindow()); throw GenreLabError.assertion("api") }
                catch DeezerCatalogPageError.api(code: 800) {}
                let denied = DeezerUnifiedCatalogue { _ in payload("{}", status: 403) }
                do { _ = try await denied.discover(.genres, window: DeezerPageWindow()); throw GenreLabError.assertion("403") }
                catch DeezerHTTPError.http(403) {}
            }
            print("D2.3 PASS: 8/8 cases")
        } catch {
            print("D2.3 FAIL: \(error)")
            exit(1)
        }
    }
}
