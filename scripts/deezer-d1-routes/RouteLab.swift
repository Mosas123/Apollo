import Foundation

enum RouteLabError: Error { case assertion(String) }

func verify(_ value: Bool, _ message: String) throws {
    guard value else { throw RouteLabError.assertion(message) }
}

@main struct RouteLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }

    static func main() async {
        do {
            try await test("all four public search routes") {
                for kind in DeezerSearchKind.allCases {
                    let r = try DeezerPublicRoutes.search(kind, query: "test", window: DeezerPageWindow())
                    try verify(r.url?.scheme == "https" && r.url?.host == "api.deezer.com" && r.url?.path == "/search/\(kind.rawValue)", "route")
                    try verify(r.httpMethod == "GET" && !r.httpShouldHandleCookies && r.value(forHTTPHeaderField: "Authorization") == nil, "headers")
                }
            }
            try await test("unicode literal plus and page offset") {
                let r = try DeezerPublicRoutes.search(.album, query: "  Beyoncé + A&B #1  ", window: DeezerPageWindow(offset: 25, limit: 5))
                guard let url = r.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw RouteLabError.assertion("URL") }
                try verify(parts.queryItems == [URLQueryItem(name: "q", value: "Beyoncé + A&B #1"), URLQueryItem(name: "limit", value: "5"), URLQueryItem(name: "index", value: "25")], "query")
                try verify(parts.percentEncodedQuery?.contains("%2B") == true, "plus")
            }
            try await test("bounds rejected") {
                for offset in [-1, 1001, Int.max] {
                    do { _ = try DeezerPageWindow(offset: offset); throw RouteLabError.assertion("offset accepted") }
                    catch let e as DeezerRouteError { try verify(e == .invalidOffset, "offset") }
                }
                for limit in [0, 51] {
                    do { _ = try DeezerPageWindow(limit: limit); throw RouteLabError.assertion("limit accepted") }
                    catch let e as DeezerHTTPError { try verify(e == .invalidLimit, "limit") }
                }
            }
            try await test("detail routes and 64-bit IDs") {
                for kind in DeezerSearchKind.allCases {
                    let r = try DeezerPublicRoutes.detail(kind, id: 3457399831)
                    try verify(r.url?.absoluteString == "https://api.deezer.com/\(kind.rawValue)/3457399831", "detail")
                    try verify(!r.httpShouldHandleCookies, "cookies")
                }
                do { _ = try DeezerPublicRoutes.detail(.track, id: 0); throw RouteLabError.assertion("ID accepted") }
                catch let e as DeezerRouteError { try verify(e == .invalidID, "ID") }
            }
            try await test("known total short page and final page") {
                let w = try DeezerPageWindow(offset: 10, limit: 5)
                try verify(try w.nextOffset(count: 3, total: 20) == 13, "short")
                try verify(try w.nextOffset(count: 3, total: 13) == nil, "last")
            }
            try await test("unknown total full short and empty") {
                let w = try DeezerPageWindow(offset: 10, limit: 5)
                try verify(try w.nextOffset(count: 5, total: nil) == 15, "full")
                try verify(try w.nextOffset(count: 2, total: nil) == nil, "short")
                try verify(try w.nextOffset(count: 0, total: 50) == nil, "empty")
            }
            try await test("pagination upper bound and malformed count") {
                let w = try DeezerPageWindow(offset: 999, limit: 5)
                try verify(try w.nextOffset(count: 2, total: 5000) == nil, "cap")
                for count in [-1, 6] {
                    do { _ = try w.nextOffset(count: count, total: nil); throw RouteLabError.assertion("count accepted") }
                    catch let e as DeezerRouteError { try verify(e == .invalidPageCount, "count") }
                }
            }
            try await test("typed tracks and untrusted next ignored") {
                let c = DeezerCatalogueSearch { r in
                    guard r.url?.path == "/search/track" else { throw RouteLabError.assertion("path") }
                    return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(#"{"data":[{"id":42,"title":"T","artist":{"id":1,"name":"A"}}],"total":12,"next":"https://example.invalid/ignored"}"#.utf8))
                }
                let p = try await c.tracks(query: "T", window: DeezerPageWindow(offset: 5, limit: 5))
                try verify(p.items.first?.id == 42 && p.nextOffset == 6, "page")
            }
            try await test("typed album artist and playlist dispatch") {
                let c = DeezerCatalogueSearch { r in
                    let body: String
                    switch r.url?.path {
                    case "/search/album": body = #"{"data":[{"id":1,"title":"A"}]}"#
                    case "/search/artist": body = #"{"data":[{"id":2,"name":"B"}]}"#
                    case "/search/playlist": body = #"{"data":[{"id":3,"title":"C"}]}"#
                    default: throw RouteLabError.assertion("route")
                    }
                    return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(body.utf8))
                }
                let w = try DeezerPageWindow()
                let a = try await c.albums(query: "x", window: w)
                let b = try await c.artists(query: "x", window: w)
                let p = try await c.playlists(query: "x", window: w)
                try verify(a.items.first?.id == 1 && b.items.first?.id == 2 && p.items.first?.id == 3, "typed")
            }
            try await test("403 preserved") {
                let c = DeezerCatalogueSearch { _ in DeezerHTTPPayload(status: 403, mimeType: "text/html", body: Data()) }
                do { _ = try await c.albums(query: "x", window: DeezerPageWindow()); throw RouteLabError.assertion("403 accepted") }
                catch let e as DeezerHTTPError { try verify(e == .http(403), "HTTP") }
            }
            try await test("API errors preserved") {
                let c = DeezerCatalogueSearch { _ in DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(#"{"error":{"code":50}}"#.utf8)) }
                do { _ = try await c.artists(query: "x", window: DeezerPageWindow()); throw RouteLabError.assertion("error accepted") }
                catch let e as DeezerCatalogPageError { try verify(e == .api(code: 50), "API") }
            }
            try await test("invalid query never exchanges") {
                let c = DeezerCatalogueSearch { _ in throw RouteLabError.assertion("unexpected exchange") }
                do { _ = try await c.playlists(query: " ", window: DeezerPageWindow()); throw RouteLabError.assertion("query accepted") }
                catch let e as DeezerHTTPError { try verify(e == .invalidQuery, "query") }
            }
            print("D1.5 PASS: 12/12 cases")
        } catch {
            print("D1.5 FAIL: \(error)")
            exit(1)
        }
    }
}
