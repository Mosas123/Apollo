import Foundation
enum ProgressiveLabError: Error { case assertion(String) }
actor ProgressiveFixture {
    private(set) var paths: [String] = []
    let denied: String?
    let releases: Bool
    init(denied: String? = nil,releases: Bool = false) { self.denied = denied; self.releases = releases }
    func exchange(_ request: URLRequest) throws -> DeezerHTTPPayload {
        let path = request.url?.path ?? ""
        paths.append(path)
        if path == denied { return .init(status:403,mimeType:"application/json",body:Data("{}".utf8)) }
        let body: String
        switch path {
        case "/chart/0/tracks","/chart/116/tracks": body = #"{"data":[{"id":9,"title":"Track","artist":{"id":2,"name":"Artist"}}],"total":1}"#
        case "/chart/0/albums","/chart/116/albums": body = #"{"data":[],"total":0}"#
        case "/chart/0/artists","/chart/116/artists": body = #"{"data":[{"id":2,"name":"A"},{"id":3,"name":"B"},{"id":4,"name":"C"},{"id":5,"name":"D"}],"total":4}"#
        case "/chart/0/playlists","/chart/116/playlists": body = #"{"data":[],"total":0}"#
        case "/genre": body = #"{"data":[{"id":0,"name":"Tous"},{"id":116,"name":"Rap/Hip Hop"}]}"#
        case "/editorial/0/selection": body = #"{"data":[],"total":0}"#
        case "/editorial/0/releases": body = releases ? #"{"data":[{"id":80,"title":"Editorial"}],"total":1}"# : #"{"data":[],"total":0}"#
        case "/artist/2/albums": body = #"{"data":[{"id":7,"title":"Recent","release_date":"2026-12-10"},{"id":8,"title":"Old","release_date":"2025-01-01"},{"id":9,"title":"Future","release_date":"2026-12-15"},{"id":10,"title":"Missing"}],"total":4}"#
        case "/artist/3/albums": body = #"{"data":[{"id":7,"title":"Recent","release_date":"2026-12-10"},{"id":6,"title":"Newest","release_date":"2026-12-14","record_type":"single"},{"id":11,"title":"Invalid","release_date":"2026-02-30"}],"total":3}"#
        case "/artist/4/albums": body = #"{"data":[],"total":0}"#
        default: throw ProgressiveLabError.assertion("unexpected "+path)
        }
        return .init(status:200,mimeType:"application/json",body:Data(body.utf8))
    }
}
@main struct ProgressiveDiscoveryLab {
    @MainActor static func make(_ f:ProgressiveFixture) -> DeezerProgressiveDiscovery {
        .init(client:DeezerUnifiedCatalogue { try await f.exchange($0) })
    }
    static let now = Date(timeIntervalSince1970:1797206400) // 2026-12-14 00:00 UTC
    @MainActor static func check(_ ok:Bool,_ note:String) throws {
        guard ok else { throw ProgressiveLabError.assertion(note) }
    }
    @MainActor static func test(_ name:String,_ body:@MainActor () async throws -> Void) async throws {
        do { try await body(); print("PASS \(name)") }
        catch { print("FAIL \(name): \(error)"); throw error }
    }
    @MainActor static func main() async {
        do {
            try await test("progressive chart events include genuine empty shelves") {
                let f = ProgressiveFixture(), d = make(f)
                var keys:[DeezerDiscoveryShelf] = [], counts:[Int] = []
                try await d.load(limit:5,includeGenres:false,asOf:now) {
                    if case .shelf(let key,let shelf) = $0 { keys.append(key); counts.append(shelf.items.count) }
                }
                try check(keys == [.chart("track"),.chart("album"),.chart("artist"),.chart("playlist")] && counts == [1,0,4,0],"events")
            }
            try await test("empty editorial releases yields dated recent shelf") {
                let f = ProgressiveFixture(), d = make(f)
                var ids:[String] = [], editorialEmpty = false
                try await d.load(editorialID:0,limit:5,asOf:now) {
                    if case .shelf(let key,let shelf) = $0 {
                        if key == .editorialReleases { editorialEmpty = shelf.items.isEmpty }
                        if key == .recentArtistReleases { ids = shelf.items.map(\.id) }
                    }
                }
                try check(editorialEmpty && ids == ["deezer:album:6","deezer:album:7"],"recent")
                let paths = await f.paths
                try check(paths.filter { $0.hasPrefix("/artist/") } == ["/artist/2/albums","/artist/3/albums","/artist/4/albums"],"budget")
            }
            try await test("populated editorial does not fetch artist discography") {
                let f = ProgressiveFixture(releases:true), d = make(f)
                var recent = false
                try await d.load(editorialID:0,limit:5,asOf:now) {
                    if case .shelf(.recentArtistReleases,_) = $0 { recent = true }
                }
                let paths = await f.paths
                try check(!recent && !paths.contains { $0.hasPrefix("/artist/") },"no fanout")
            }
            try await test("genre scope is not silently mapped to editorial") {
                let f = ProgressiveFixture(), d = make(f)
                try await d.load(genreID:116,limit:5,includeGenres:false,asOf:now) { _ in }
                let paths = await f.paths
                try check(paths.count == 4 && paths.allSatisfy { $0.hasPrefix("/chart/116/") },"scope")
            }
            try await test("genre IDs are preserved") {
                let d = make(ProgressiveFixture())
                var keys:[String?] = []
                try await d.load(limit:5,asOf:now) {
                    if case .genres(let moods) = $0 { keys = moods.map(\.params) }
                }
                try check(keys == ["deezer:genre:116"],"genres")
            }
            try await test("denial preserves earlier events but stops later requests") {
                let f = ProgressiveFixture(denied:"/editorial/0/releases"), d = make(f)
                var count = 0
                do { try await d.load(editorialID:0,limit:5,asOf:now) { _ in count += 1 }; throw ProgressiveLabError.assertion("accepted denial") }
                catch DeezerHTTPError.http(403) {}
                let paths = await f.paths
                try check(count == 6 && paths.last == "/editorial/0/releases" && paths.count == 7,"stop")
            }
            try await test("callback cancellation stops before next request") {
                let f = ProgressiveFixture(), d = make(f)
                let t = Task { @MainActor in
                    do {
                        try await d.load(editorialID:0,limit:5,asOf:now) { _ in withUnsafeCurrentTask { $0?.cancel() } }
                        throw ProgressiveLabError.assertion("cancel accepted")
                    } catch is CancellationError {}
                }
                try await t.value
                let paths = await f.paths
                try check(paths == ["/chart/0/tracks"],"cancel")
            }
            try await test("shared cache reuses exact route requests") {
                let f = ProgressiveFixture(), d = make(f)
                for _ in 0..<2 { try await d.load(editorialID:0,limit:5,asOf:now) { _ in } }
                let paths = await f.paths
                try check(paths.count == 10 && Set(paths).count == 10,"cache")
            }
            try await test("invalid request rejected before exchange") {
                let f = ProgressiveFixture(), d = make(f)
                do { try await d.load(genreID:-1,asOf:now) { _ in }; throw ProgressiveLabError.assertion("invalid") }
                catch CatalogError.invalidResponse {}
                let paths = await f.paths
                try check(paths.isEmpty,"invalid")
            }
            try await test("conflicting duplicate dates excluded and tie order stable") {
                let data = Data(#"[{"id":1,"title":"X","release_date":"2026-12-10"},{"id":1,"title":"X","release_date":"2026-12-11"},{"id":3,"title":"Z","release_date":"2026-12-12"},{"id":2,"title":"Y","release_date":"2026-12-12"}]"#.utf8)
                let rows = try JSONDecoder().decode([DeezerAlbumSearchItem].self,from:data)
                try check(DeezerProgressiveDiscovery.recent(rows,asOf:now,limit:5).map(\.id) == [2,3],"conflicts")
            }
            print("D5.2D PASS: 10/10 cases")
        } catch { print("D5.2D FAIL \(error)"); exit(1) }
    }
}
