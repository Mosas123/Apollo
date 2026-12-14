import Foundation

enum PodcastLabError: Error { case assertion(String) }
func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw PodcastLabError.assertion(message) }
}
func payload(_ body: String, status: Int = 200) -> DeezerHTTPPayload {
    DeezerHTTPPayload(status: status, mimeType: "application/json", body: Data(body.utf8))
}
actor Recorder {
    private(set) var urls: [String] = []
    func hit(_ request: URLRequest) { urls.append(request.url?.absoluteString ?? "") }
}
let chart = #"{"data":[{"id":7,"title":"Show","available":false,"fans":123,"picture_xl":"https://example.invalid/p.jpg"},{"id":8,"title":"Other"}],"total":4}"#
let show = #"{"id":7,"title":"Show","description":"Description","available":true,"fans":123}"#
let episodes = #"{"data":[{"id":9,"title":"Episode","duration":1800,"release_date":"2025-01-01","podcast":{"id":7,"title":"Show"}},{"id":10,"title":"Older","available":false}],"total":4,"next":"https://example.invalid/next"}"#
let episode = #"{"id":9,"title":"Episode","description":"Notes","duration":1800,"available":true,"release_date":"2025-01-01","podcast":{"id":7,"title":"Show"},"picture_xl":"https://example.invalid/e.jpg","stream":"https://example.invalid/audio"}"#

@main struct PodcastLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    static func main() async {
        do {
            try await test("four fixed routes and caller pagination") {
                let w = try DeezerPageWindow(offset: 2, limit: 5)
                for (route,path) in [(DeezerDiscoveryRoute.podcastChart(genreID: 0),"/chart/0/podcasts"),(.podcastEpisodes(id: 7),"/podcast/7/episodes")] {
                    let r = try route.request(window: w)
                    try check(r.url?.host == "api.deezer.com" && r.url?.path == path && r.url?.query == "limit=5&index=2", "list")
                }
                for (route,path) in [(DeezerDiscoveryRoute.podcast(id: 7),"/podcast/7"),(.episode(id: 9),"/episode/9")] {
                    let r = try route.request(window: DeezerPageWindow())
                    try check(r.url?.path == path && r.url?.query == nil && r.httpMethod == "GET" && !r.httpShouldHandleCookies, "detail")
                }
            }
            try await test("invalid IDs and detail offsets denied") {
                let c = DeezerUnifiedCatalogue { _ in throw PodcastLabError.assertion("exchange") }
                for route in [DeezerDiscoveryRoute.podcastChart(genreID: -1),.podcast(id: 0),.podcastEpisodes(id: -1),.episode(id: 0)] {
                    do { _ = try await c.discover(route, window: DeezerPageWindow()); throw PodcastLabError.assertion("id") }
                    catch DeezerRouteError.invalidID {}
                }
                do { _ = try await c.discover(.episode(id: 9), window: DeezerPageWindow(offset: 1)); throw PodcastLabError.assertion("offset") }
                catch DeezerRouteError.invalidOffset {}
            }
            try await test("podcast chart preserves order and optional availability") {
                let c = DeezerUnifiedCatalogue { _ in payload(chart) }
                guard case .podcasts(let p) = try await c.discover(.podcastChart(genreID: 0), window: DeezerPageWindow(limit: 2)) else { throw PodcastLabError.assertion("type") }
                try check(p.items.map(\.id) == [7,8] && p.items[0].available == false && p.items[1].available == nil && p.nextOffset == 2, "chart")
            }
            try await test("show and episode identity and metadata") {
                let c = DeezerUnifiedCatalogue { r in payload(r.url?.path.hasPrefix("/podcast/") == true ? show : episode) }
                let w = try DeezerPageWindow()
                guard case .podcast(let p) = try await c.discover(.podcast(id: 7), window: w),
                      case .episode(let e) = try await c.discover(.episode(id: 9), window: w) else { throw PodcastLabError.assertion("type") }
                try check(p.id == 7 && p.description == "Description" && p.fans == 123 && e.id == 9 && e.podcast?.id == 7 && e.duration == 1800 && e.releaseDate == "2025-01-01", "metadata")
                do { _ = try await c.discover(.episode(id: 10), window: w); throw PodcastLabError.assertion("wrong id") }
                catch DeezerDetailError.identityMismatch {}
            }
            try await test("episode list parent context and missing parent preserved") {
                let c = DeezerUnifiedCatalogue { _ in payload(episodes) }
                guard case .podcastEpisodes(let p) = try await c.discover(.podcastEpisodes(id: 7), window: DeezerPageWindow(limit: 2)) else { throw PodcastLabError.assertion("type") }
                try check(p.podcastID == 7 && p.page.items.map(\.id) == [9,10] && p.page.items[1].podcast == nil && p.page.nextOffset == 2, "page")
                do { _ = try await c.discover(.podcastEpisodes(id: 8), window: DeezerPageWindow(limit: 2)); throw PodcastLabError.assertion("wrong parent") }
                catch DeezerDetailError.identityMismatch {}
            }
            try await test("shared cache separates nonmusic and music namespaces") {
                let rec = Recorder()
                let c = DeezerUnifiedCatalogue { r in
                    await rec.hit(r)
                    switch r.url?.path {
                    case "/podcast/7": return payload(show)
                    case "/podcast/7/episodes": return payload(episodes)
                    case "/album/7": return payload(#"{"id":7,"title":"Album"}"#)
                    default: throw PodcastLabError.assertion("unexpected route")
                    }
                }
                for _ in 0..<2 {
                    _ = try await c.discover(.podcast(id: 7), window: DeezerPageWindow())
                    _ = try await c.discover(.podcastEpisodes(id: 7), window: DeezerPageWindow(limit: 2))
                    _ = try await c.detail(.album, id: 7)
                }
                let urls = await rec.urls
                try check(urls.count == 3 && Set(urls).count == 3, "cache")
            }
            try await test("malformed metadata and error envelopes rejected") {
                let bad = DeezerUnifiedCatalogue { _ in payload(#"{"id":9,"title":"Episode","duration":-1}"#) }
                do { _ = try await bad.discover(.episode(id: 9), window: DeezerPageWindow()); throw PodcastLabError.assertion("duration") }
                catch DeezerDetailError.invalidEntity {}
                let api = DeezerUnifiedCatalogue { _ in payload(#"{"error":{"code":800}}"#) }
                do { _ = try await api.discover(.podcast(id: 7), window: DeezerPageWindow()); throw PodcastLabError.assertion("api") }
                catch DeezerCatalogPageError.api(code: 800) {}
            }
            try await test("HTTP denial not retried or cached") {
                let rec = Recorder()
                let c = DeezerUnifiedCatalogue { r in await rec.hit(r); return payload("{}", status: 403) }
                for _ in 0..<2 {
                    do { _ = try await c.discover(.podcastChart(genreID: 0), window: DeezerPageWindow()); throw PodcastLabError.assertion("403") }
                    catch DeezerHTTPError.http(403) {}
                }
                let urls = await rec.urls
                try check(urls.count == 2, "retry/cache")
            }
            print("D2.7 PASS: 8/8 cases")
        } catch {
            print("D2.7 FAIL: \(error)")
            exit(1)
        }
    }
}
