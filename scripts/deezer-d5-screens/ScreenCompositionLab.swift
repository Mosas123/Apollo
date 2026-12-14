import Foundation
enum ScreenLabError: Error { case assertion(String) }
actor ScreenFixture {
    private(set) var paths: [String] = []
    let empty: Bool
    let fail: String?
    init(empty: Bool = false, fail: String? = nil) { self.empty = empty; self.fail = fail }
    func exchange(_ request: URLRequest) throws -> DeezerHTTPPayload {
        let path = request.url?.path ?? ""
        paths.append(path)
        if path == fail { return .init(status:403,mimeType:"application/json",body:Data("{}".utf8)) }
        let body: String
        if empty { body = #"{"data":[],"total":0}"# }
        else {
            switch request.url?.lastPathComponent {
            case "track","tracks": body = #"{"data":[{"id":9,"title":"First","artist":{"id":2,"name":"Artist"}},{"id":1,"title":"Second","artist":{"id":2,"name":"Artist"}}],"total":5}"#
            case "album","albums": body = #"{"data":[{"id":7,"title":"Album"}],"total":1}"#
            case "artist","artists": body = #"{"data":[{"id":2,"name":"Artist"}],"total":1}"#
            case "playlist","playlists": body = #"{"data":[{"id":4,"title":"Public","public":true},{"id":5,"title":"Private","public":false}],"total":2}"#
            case "genre": body = #"{"data":[{"id":0,"name":"All"},{"id":152,"name":"Rock"},{"id":12,"name":"Rock"}],"total":3}"#
            default: throw ScreenLabError.assertion("unexpected route "+path)
            }
        }
        return .init(status:200,mimeType:"application/json",body:Data(body.utf8))
    }
}
@main struct ScreenCompositionLab {
    @MainActor static func screen(_ f: ScreenFixture) -> DeezerScreenComposition {
        .init(client:DeezerUnifiedCatalogue { request in try await f.exchange(request) })
    }
    @MainActor static func check(_ ok:Bool,_ note:String) throws { guard ok else { throw ScreenLabError.assertion(note) } }
    @MainActor static func test(_ name:String,_ body:@MainActor () async throws -> Void) async throws {
        do { try await body(); print("PASS \(name)") }
        catch { print("FAIL \(name): \(error)"); throw error }
    }
    @MainActor static func main() async {
        do {
            try await test("search projects four music sections") {
                let f = ScreenFixture(), s = screen(f)
                let result = try await s.search(query:"Artist",limit:5)
                try check(result.map(\.title) == ["Songs","Albums","Artists","Playlists"],"sections")
                let paths = await f.paths
                try check(paths == ["/search/track","/search/album","/search/artist","/search/playlist"],"routes")
            }
            try await test("home preserves chart order and canonical keys") {
                let s = screen(ScreenFixture())
                let h = try await s.home(limit:5)
                try check(h.sections.map(\.title) == ["Top tracks","Top albums","Top artists","Top playlists"],"shelves")
                let ids = h.sections[0].items.compactMap { item -> String? in
                    if case .song(let row) = item { return row.videoId }
                    return nil
                }
                try check(ids == ["deezer:track:9","deezer:track:1"] && h.continuation == nil && h.chips.isEmpty,"identity")
            }
            try await test("private playlists excluded in both screens") {
                let s = screen(ScreenFixture())
                let h = try await s.home(limit:5), q = try await s.search(query:"Artist",limit:5)
                for items in [h.sections[3].items,q[3].items] {
                    try check(items.count == 1,"count")
                    guard case .playlist(let p) = items[0] else { throw ScreenLabError.assertion("playlist") }
                    try check(p.id == "deezer:playlist:4","public")
                }
            }
            try await test("home and explore share cache and preserve genre IDs") {
                let f = ScreenFixture(), s = screen(f)
                _ = try await s.home(limit:5)
                let e = try await s.explore(limit:5)
                let paths = await f.paths
                try check(paths.count == 5 && paths.last == "/genre","cache")
                try check(e.count == 5 && e[0].kind == .rows && e[1].kind == .cards && e[4].kind == .moods,"layout")
                try check(e[4].moods.map(\.params) == ["deezer:genre:152","deezer:genre:12"],"scopes")
            }
            try await test("genre drilldown uses qualified ID not display label") {
                let f = ScreenFixture(), s = screen(f)
                let e = try await s.genre(MoodItem(title:"Translated",params:"deezer:genre:152"),limit:5)
                let paths = await f.paths
                try check(e.count == 4 && paths.count == 4 && paths.allSatisfy { $0.hasPrefix("/chart/152/") },"genre")
            }
            try await test("invalid genre scope never starts exchange") {
                let f = ScreenFixture(), s = screen(f)
                for key in ["deezer:editorial:12","deezer:genre:0","deezer:genre:01","deezer:genre:-1","browse123"] {
                    do { _ = try await s.genre(MoodItem(title:"Rock",params:key)); throw ScreenLabError.assertion("accepted "+key) }
                    catch CatalogError.invalidResponse {}
                }
                let paths = await f.paths
                try check(paths.isEmpty,"no exchange")
            }
            try await test("genuine empty screens") {
                let s = screen(ScreenFixture(empty:true))
                let h = try await s.home(), e = try await s.explore(), q = try await s.search(query:"Artist")
                try check(h.sections.isEmpty && e.isEmpty && q.isEmpty,"empty")
            }
            try await test("chart denial aborts without retry or fallback") {
                let f = ScreenFixture(fail:"/chart/0/albums"), s = screen(f)
                do { _ = try await s.home(); throw ScreenLabError.assertion("accepted") }
                catch DeezerHTTPError.http(403) {}
                let paths = await f.paths
                try check(paths == ["/chart/0/tracks","/chart/0/albums"],"fail closed")
            }
            try await test("search denial aborts without fallback") {
                let f = ScreenFixture(fail:"/search/track"), s = screen(f)
                do { _ = try await s.search(query:"Artist"); throw ScreenLabError.assertion("accepted") }
                catch DeezerHTTPError.http(403) {}
                let paths = await f.paths
                try check(paths == ["/search/track"],"no fallback")
            }
            try await test("cancelled operation never starts exchange") {
                let f = ScreenFixture(), s = screen(f)
                let task = Task { @MainActor in
                    withUnsafeCurrentTask { $0?.cancel() }
                    do { _ = try await s.home(); throw ScreenLabError.assertion("accepted") }
                    catch is CancellationError {}
                }
                try await task.value
                let paths = await f.paths
                try check(paths.isEmpty,"cancelled")
            }
            print("D5.1A PASS: 10/10 cases")
        } catch { print("D5.1A FAIL \(error)"); exit(1) }
    }
}
