import Foundation

enum AdvancedLabError: Error { case assertion(String) }
func check(_ value: Bool, _ label: String) throws {
    guard value else { throw AdvancedLabError.assertion(label) }
}
actor Recorder {
    private(set) var paths: [String] = []
    func record(_ request: URLRequest) { paths.append(request.url?.absoluteString ?? "") }
}
func payload(_ body: String, status: Int = 200) -> DeezerHTTPPayload {
    DeezerHTTPPayload(status: status, mimeType: "application/json", body: Data(body.utf8))
}
let trackFixture = #"{"id":3457399831,"title":"DUMBO","isrc":"USSM12503074","artist":{"id":4495513,"name":"Travis Scott"}}"#
let albumFixture = #"{"id":787248701,"title":"Example album","upc":"602445790098"}"#
func expectQueryError(_ q: DeezerAdvancedQuery) throws {
    do { _ = try q.encodedQuery(); throw AdvancedLabError.assertion("accepted query") }
    catch DeezerHTTPError.invalidQuery {}
}
@main struct AdvancedLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    static func main() async {
        do {
            try await test("typed query and URL encoding") {
                let query = DeezerAdvancedQuery(artist: " AC/DC ", album: "Björk + Friends", track: "Song", label: "Label", minimumDuration: 100, maximumDuration: 300, minimumBPM: 90, maximumBPM: 140)
                let text = try query.encodedQuery()
                try check(text == #"artist:"AC/DC" album:"Björk + Friends" track:"Song" label:"Label" dur_min:100 dur_max:300 bpm_min:90 bpm_max:140"#, "query")
                let request = try DeezerPublicRoutes.search(.track, query: text, window: DeezerPageWindow(offset: 10, limit: 5))
                let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                try check(parts.queryItems?.first(where: { $0.name == "q" })?.value == text && parts.queryItems?.first(where: { $0.name == "index" })?.value == "10", "encoded")
                try check(request.url?.absoluteString.contains("%2B") == true, "plus")
            }
            try await test("invalid or oversized fields and ranges") {
                for q in [DeezerAdvancedQuery(), DeezerAdvancedQuery(artist: " "), DeezerAdvancedQuery(artist: "A\" label:\"B"), DeezerAdvancedQuery(artist: "A\\B"), DeezerAdvancedQuery(track: "A\nB"), DeezerAdvancedQuery(track: String(repeating: "a", count: 161)), DeezerAdvancedQuery(minimumDuration: 500, maximumDuration: 10), DeezerAdvancedQuery(minimumBPM: 0), DeezerAdvancedQuery(maximumBPM: 1001), DeezerAdvancedQuery(artist: String(repeating: "a", count: 150), album: String(repeating: "b", count: 150), track: String(repeating: "c", count: 150), label: String(repeating: "d", count: 150))] {
                    try expectQueryError(q)
                }
            }
            try await test("ISRC and UPC canonical requests") {
                let t = try DeezerExactCode.isrc(" ussm12503074 ").request()
                let a = try DeezerExactCode.upc("602445790098").request()
                let b = try DeezerExactCode.upc("0602445790098").request()
                try check(t.url?.path == "/track/isrc:USSM12503074", "ISRC")
                try check(a.url?.path == "/album/upc:0602445790098" && a.url == b.url, "UPC")
                try check(t.url?.host == "api.deezer.com" && a.httpMethod == "GET" && !a.httpShouldHandleCookies, "policy")
            }
            try await test("invalid codes rejected before exchange") {
                for code in [DeezerExactCode.isrc("bad"), .isrc("USSM1250307X"), .upc("602445790099"), .upc("000000000000"), .upc("12/345678901"), .upc("123")] {
                    do { _ = try code.request(); throw AdvancedLabError.assertion("accepted code") }
                    catch DeezerRouteError.invalidID {}
                }
            }
            try await test("advanced search shared cache and pagination") {
                let recorder = Recorder()
                let client = DeezerUnifiedCatalogue { request in
                    await recorder.record(request)
                    return payload(#"{"data":[{"id":1,"title":"A","artist":{"id":2,"name":"B"}}],"total":3}"#)
                }
                let query = DeezerAdvancedQuery(artist: "B")
                let window = try DeezerPageWindow(limit: 1)
                guard case .tracks(let page) = try await client.advancedSearch(query, window: window) else { throw AdvancedLabError.assertion("type") }
                try check(page.nextOffset == 1 && page.items.first?.id == 1, "page")
                _ = try await client.advancedSearch(query, window: window)
                _ = try await client.search(.track, query: query.encodedQuery(), window: window)
                _ = try await client.advancedSearch(query, window: DeezerPageWindow(offset: 1, limit: 1))
                let paths = await recorder.paths
                try check(paths.count == 2, "shared keys")
            }
            try await test("exact lookups verify codes and reuse cache") {
                let recorder = Recorder()
                let client = DeezerUnifiedCatalogue { request in
                    await recorder.record(request)
                    return payload(request.url?.path.hasPrefix("/track/") == true ? trackFixture : albumFixture)
                }
                guard case .track(let t) = try await client.exact(.isrc("ussm12503074")),
                      case .album(let a) = try await client.exact(.upc("602445790098")) else { throw AdvancedLabError.assertion("types") }
                try check(t.id == 3457399831 && a.id == 787248701, "IDs")
                _ = try await client.exact(.isrc("USSM12503074"))
                _ = try await client.exact(.upc("0602445790098"))
                let paths = await recorder.paths
                try check(paths.count == 2, "canonical cache")
            }
            try await test("wrong or missing identity not cached") {
                let recorder = Recorder()
                let client = DeezerUnifiedCatalogue { request in
                    await recorder.record(request)
                    return payload(request.url?.path.hasPrefix("/track/") == true ? trackFixture.replacingOccurrences(of: "USSM12503074", with: "USSM12503075") : #"{"id":2,"title":"Unknown"}"#)
                }
                for code in [DeezerExactCode.isrc("USSM12503074"), .isrc("USSM12503074"), .upc("602445790098")] {
                    do { _ = try await client.exact(code); throw AdvancedLabError.assertion("wrong identity accepted") }
                    catch DeezerDetailError.identityMismatch {}
                }
                let paths = await recorder.paths
                try check(paths.count == 3, "no failure caching")
            }
            try await test("exact errors stop without retry") {
                let recorder = Recorder()
                let client = DeezerUnifiedCatalogue { request in
                    await recorder.record(request)
                    return payload("{}", status: 403)
                }
                do { _ = try await client.exact(.isrc("USSM12503074")); throw AdvancedLabError.assertion("403") }
                catch DeezerHTTPError.http(403) {}
                let paths = await recorder.paths
                try check(paths.count == 1, "retry")
                let api = DeezerUnifiedCatalogue { _ in payload(#"{"error":{"code":800}}"#) }
                do { _ = try await api.exact(.upc("602445790098")); throw AdvancedLabError.assertion("API error") }
                catch DeezerDetailError.api(code: 800) {}
            }
            print("D2.1 PASS: 8/8 cases")
        } catch {
            print("D2.1 FAIL: \(error)")
            exit(1)
        }
    }
}
