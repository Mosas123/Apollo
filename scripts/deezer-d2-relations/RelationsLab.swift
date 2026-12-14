import Foundation

enum RelationsLabError: Error { case assertion(String) }
func check(_ value: Bool, _ message: String) throws {
    guard value else { throw RelationsLabError.assertion(message) }
}
actor Recorder {
    private(set) var urls: [String] = []
    func record(_ r: URLRequest) { urls.append(r.url?.absoluteString ?? "") }
}
func payload(_ body: String, status: Int = 200) -> DeezerHTTPPayload {
    DeezerHTTPPayload(status: status, mimeType: "application/json", body: Data(body.utf8))
}
let tracks = #"{"data":[{"id":9,"title":"Collaboration","artist":{"id":2,"name":"Guest"}},{"id":1,"title":"Solo","artist":{"id":42,"name":"Artist"}}],"total":5}"#
let albums = #"{"data":[{"id":7,"title":"Album","record_type":"album"},{"id":8,"title":"Single","record_type":"single"}],"total":2}"#
let artists = #"{"data":[{"id":8,"name":"Related"}],"total":1}"#
let playlists = #"{"data":[{"id":4,"title":"Playlist","public":true}],"total":1}"#
let sparse = #"{"data":[{"id":19,"title":"Disc two","disk_number":2,"track_position":1,"duration":240,"title_version":"Live","readable":false,"explicit_lyrics":true,"rank":42},{"id":10,"title":"Other","disk_number":1,"track_position":2,"album":{"id":7,"title":"Album"}}],"total":5,"next":"https://example.invalid/next"}"#
let repeated = #"{"data":[{"id":19,"title":"Repeat"},{"id":19,"title":"Repeat"},{"id":10,"title":"Other","album":{"id":8,"title":"Different album"}}],"total":3}"#

@main struct RelationsLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    static func main() async {
        do {
            try await test("six fixed relationship routes and paging") {
                let w = try DeezerPageWindow(offset: 5, limit: 10)
                for (route,path) in [(DeezerDiscoveryRoute.artistTop(id: 42),"/artist/42/top"),(.artistAlbums(id: 42),"/artist/42/albums"),(.artistRelated(id: 42),"/artist/42/related"),(.artistPlaylists(id: 42),"/artist/42/playlists"),(.albumTracks(id: 7),"/album/7/tracks"),(.playlistTracks(id: 4),"/playlist/4/tracks")] {
                    let req = try route.request(window: w)
                    try check(req.url?.host == "api.deezer.com" && req.url?.path == path && req.url?.query == "limit=10&index=5", "route")
                    try check(req.httpMethod == "GET" && !req.httpShouldHandleCookies, "policy")
                }
            }
            try await test("invalid relationship IDs never hit transport") {
                let c = DeezerUnifiedCatalogue { _ in throw RelationsLabError.assertion("unexpected exchange") }
                for route in [DeezerDiscoveryRoute.artistTop(id: 0),.artistAlbums(id: -1),.artistRelated(id: 0),.artistPlaylists(id: -1),.albumTracks(id: 0),.playlistTracks(id: -1)] {
                    do { _ = try await c.discover(route, window: DeezerPageWindow()); throw RelationsLabError.assertion("accepted") }
                    catch DeezerRouteError.invalidID {}
                }
            }
            try await test("artist top includes credited collaborations in provider order") {
                let c = DeezerUnifiedCatalogue { _ in payload(tracks) }
                guard case .tracks(let t) = try await c.discover(.artistTop(id: 42), window: DeezerPageWindow(limit: 2)) else { throw RelationsLabError.assertion("type") }
                try check(t.items.map(\.id) == [9,1] && t.items[0].artist.id == 2 && t.nextOffset == 2, "credit/order")
            }
            try await test("discography related artists and artist playlists") {
                let c = DeezerUnifiedCatalogue { r in
                    switch r.url?.lastPathComponent {
                    case "albums": return payload(albums)
                    case "related": return payload(artists)
                    case "playlists": return payload(playlists)
                    default: throw RelationsLabError.assertion("route")
                    }
                }
                let w = try DeezerPageWindow()
                guard case .albums(let a) = try await c.discover(.artistAlbums(id: 42), window: w),
                      case .artists(let r) = try await c.discover(.artistRelated(id: 42), window: w),
                      case .playlists(let p) = try await c.discover(.artistPlaylists(id: 42), window: w) else { throw RelationsLabError.assertion("types") }
                try check(a.items.map(\.recordType) == ["album","single"] && r.items.first?.id == 8 && p.items.first?.isPublic == true, "relations")
            }
            try await test("sparse album tracks keep disc position and optional metadata") {
                let c = DeezerUnifiedCatalogue { _ in payload(sparse) }
                guard case .relationTracks(let p) = try await c.discover(.albumTracks(id: 7), window: DeezerPageWindow(limit: 2)) else { throw RelationsLabError.assertion("type") }
                try check(p.parent == .album(7) && p.items.map(\.id) == [19,10] && p.items[0].album == nil && p.items[0].artist == nil, "sparse")
                try check(p.items[0].diskNumber == 2 && p.items[0].trackPosition == 1 && p.items[0].titleVersion == "Live" && p.items[0].readable == false && p.items[0].explicitLyrics == true && p.items[0].rank == 42, "metadata")
                try check(p.offset == 0 && p.nextOffset == 2 && !p.reachedOffsetBound, "page")
            }
            try await test("playlist repeats and different albums are preserved") {
                let c = DeezerUnifiedCatalogue { _ in payload(repeated) }
                guard case .relationTracks(let p) = try await c.discover(.playlistTracks(id: 4), window: DeezerPageWindow()) else { throw RelationsLabError.assertion("type") }
                try check(p.parent == .playlist(4) && p.items.map(\.id) == [19,19,10] && p.items[2].album?.id == 8 && p.nextOffset == nil, "repeats")
            }
            try await test("album parent mismatch and impossible counts rejected") {
                let c = DeezerUnifiedCatalogue { _ in payload(repeated) }
                do { _ = try await c.discover(.albumTracks(id: 7), window: DeezerPageWindow()); throw RelationsLabError.assertion("wrong album") }
                catch DeezerDetailError.identityMismatch {}
                let wrongTotal = DeezerUnifiedCatalogue { _ in payload(#"{"data":[{"id":1,"title":"A"}],"total":0}"#) }
                do { _ = try await wrongTotal.discover(.playlistTracks(id: 4), window: DeezerPageWindow()); throw RelationsLabError.assertion("total") }
                catch DeezerRouteError.invalidPageCount {}
                let invalid = DeezerUnifiedCatalogue { _ in payload(#"{"data":[{"id":1,"title":"A","disk_number":0}]}"#) }
                do { _ = try await invalid.discover(.albumTracks(id: 7), window: DeezerPageWindow()); throw RelationsLabError.assertion("disc") }
                catch DeezerDetailError.invalidEntity {}
            }
            try await test("shared cache keys separate parent and offset, ignore next URL") {
                let rec = Recorder()
                let c = DeezerUnifiedCatalogue { r in await rec.record(r); return payload(sparse) }
                for _ in 0..<2 {
                    _ = try await c.discover(.albumTracks(id: 7), window: DeezerPageWindow(limit: 2))
                    _ = try await c.discover(.albumTracks(id: 7), window: DeezerPageWindow(offset: 2, limit: 2))
                    _ = try await c.discover(.playlistTracks(id: 7), window: DeezerPageWindow(limit: 2))
                }
                let urls = await rec.urls
                try check(urls.count == 3 && Set(urls).count == 3 && urls.allSatisfy { $0.hasPrefix("https://api.deezer.com/") }, "cache")
            }
            try await test("explicit bounded pagination termination") {
                let c = DeezerUnifiedCatalogue { _ in payload(#"{"data":[{"id":1,"title":"A"}],"total":1500}"#) }
                guard case .relationTracks(let p) = try await c.discover(.playlistTracks(id: 4), window: DeezerPageWindow(offset: 1000, limit: 1)) else { throw RelationsLabError.assertion("type") }
                try check(p.nextOffset == nil && p.reachedOffsetBound && p.total == 1500, "not silently complete")
                let empty = DeezerUnifiedCatalogue { _ in payload(#"{"data":[],"total":0}"#) }
                guard case .relationTracks(let e) = try await empty.discover(.albumTracks(id: 7), window: DeezerPageWindow()) else { throw RelationsLabError.assertion("type") }
                try check(e.items.isEmpty && !e.reachedOffsetBound && e.nextOffset == nil, "empty")
            }
            try await test("API and HTTP errors not cached or retried") {
                let rec = Recorder()
                let c = DeezerUnifiedCatalogue { r in await rec.record(r); return payload(#"{"error":{"code":800}}"#) }
                for _ in 0..<2 {
                    do { _ = try await c.discover(.albumTracks(id: 7), window: DeezerPageWindow()); throw RelationsLabError.assertion("api") }
                    catch DeezerDetailError.api(code: 800) {}
                }
                let urls = await rec.urls
                try check(urls.count == 2, "error cache")
                let denied = DeezerUnifiedCatalogue { _ in payload("{}", status: 403) }
                do { _ = try await denied.discover(.playlistTracks(id: 4), window: DeezerPageWindow()); throw RelationsLabError.assertion("403") }
                catch DeezerHTTPError.http(403) {}
            }
            print("D2.4 PASS: 10/10 cases")
        } catch {
            print("D2.4 FAIL: \(error)")
            exit(1)
        }
    }
}
