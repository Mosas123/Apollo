import Foundation
enum RecommendationLabError: Error { case assertion(String) }
actor RecommendationFixture {
    private(set) var paths: [String] = []
    let deny: String?
    let empty: Bool
    init(deny: String? = nil, empty: Bool = false) { self.deny = deny; self.empty = empty }
    func exchange(_ request: URLRequest) throws -> DeezerHTTPPayload {
        let path = request.url?.path ?? ""
        paths.append(path)
        if path == deny { return .init(status:403,mimeType:"application/json",body:Data("{}".utf8)) }
        guard path.hasSuffix("/radio"), request.url?.query == "limit=20" else {
            throw RecommendationLabError.assertion("unexpected request "+path)
        }
        let body: String
        if empty { body = #"{"data":[]}"# }
        else if path == "/artist/2/radio" {
            body = #"{"data":[{"id":9,"title":"Seed"},{"id":10,"title":"A","explicit_lyrics":false,"readable":false},{"id":11,"title":"B","explicit_lyrics":true},{"id":12,"title":"C"}]}"#
        } else if path == "/artist/3/radio" {
            body = #"{"data":[{"id":20,"title":"D","explicit_lyrics":false},{"id":10,"title":"A"},{"id":21,"title":"A","explicit_lyrics":false}]}"#
        } else { body = #"{"data":[]}"# }
        return .init(status:200,mimeType:"application/json",body:Data(body.utf8))
    }
}
@main struct RecommendationsLab {
    static func seed(_ id:Int64 = 9, artist:String = "deezer:artist:2", source:CatalogSource = .deezer) -> CatalogTrack {
        .init(id:"deezer:track:\(id)",source:source,title:"Fixture",
            artists:[.init(id:artist,name:"Same display name",artworkURL:nil)],album:nil,durationMS:0,
            isrc:nil,artworkURL:nil,externalURL:nil,isExplicit:false)
    }
    static func make(_ f:RecommendationFixture) -> DeezerRecommendations {
        .init(client:DeezerUnifiedCatalogue { try await f.exchange($0) })
    }
    static func check(_ condition:Bool,_ name:String) throws {
        guard condition else { throw RecommendationLabError.assertion(name) }
    }
    @MainActor static func test(_ name:String,_ body:@MainActor () async throws -> Void) async throws {
        do { try await body(); print("PASS \(name)") }
        catch { print("FAIL \(name): \(error)"); throw error }
    }
    @MainActor static func main() async {
        do {
            try await test("canonical artist routes need no name or ISRC lookup") {
                let f = RecommendationFixture(), r = make(f)
                let rows = try await r.recommend(seeds:[seed(),seed(8,artist:"deezer:artist:3")],excludedCatalogueIDs:[])
                let paths = await f.paths
                try check(paths == ["/artist/2/radio","/artist/3/radio"],"requests")
                try check(rows.map(\.catalogueID) == ["deezer:track:20","deezer:track:10","deezer:track:11","deezer:track:21","deezer:track:12"],"round robin")
            }
            try await test("duplicate artist seeds issue one request even with same name") {
                let f = RecommendationFixture(), r = make(f)
                _ = try await r.recommend(seeds:[seed(),seed(8),seed(7,artist:"deezer:artist:3")],excludedCatalogueIDs:[])
                let paths = await f.paths
                try check(paths.count == 2,"dedup")
            }
            try await test("exclude queue history and every canonical seed") {
                let r = make(RecommendationFixture())
                let rows = try await r.recommend(seeds:[seed(),seed(11)],excludedCatalogueIDs:["deezer:track:10"])
                try check(rows.map(\.catalogueID) == ["deezer:track:12"],"exclusion")
            }
            try await test("distinct editions survive identical titles and keep origin") {
                let r = make(RecommendationFixture())
                let rows = try await r.recommend(seeds:[seed(),seed(8,artist:"deezer:artist:3")],excludedCatalogueIDs:[])
                let same = rows.filter { $0.row.title == "A" }
                try check(same.map(\.catalogueID) == ["deezer:track:10","deezer:track:21"] && same.map(\.seedArtistID) == [2,3],"identity")
            }
            try await test("Deezer readable is not independent audio eligibility; explicit unknown hidden") {
                let r = make(RecommendationFixture())
                let rows = try await r.recommend(seeds:[seed()],excludedCatalogueIDs:[],hideExplicit:true)
                try check(rows.count == 1 && rows[0].row.id == 10 && rows[0].row.readable == false,"policy")
            }
            try await test("foreign or malformed seeds never trigger name fallback") {
                let f = RecommendationFixture(), r = make(f)
                let rows = try await r.recommend(seeds:[seed(source:.spotify),seed(8,artist:"deezer:artist:02"),seed(7,artist:"spotify:artist:abc")],excludedCatalogueIDs:[])
                let paths = await f.paths
                try check(rows.isEmpty && paths.isEmpty,"no exchange")
            }
            try await test("bounded artist fanout and output cap") {
                let f = RecommendationFixture(), r = make(f)
                let seeds = (2...12).map { seed(Int64(100+$0),artist:"deezer:artist:\($0)") }
                let rows = try await r.recommend(seeds:seeds,excludedCatalogueIDs:[],limit:2)
                let paths = await f.paths
                try check(paths.count == 5 && rows.count == 2,"budget")
                do { _ = try await r.recommend(seeds:[],excludedCatalogueIDs:[],limit:51); throw RecommendationLabError.assertion("limit") }
                catch DeezerRecommendationError.invalidLimit {}
                do { _ = try await r.recommend(seeds:Array(repeating:seed(),count:101),excludedCatalogueIDs:[]); throw RecommendationLabError.assertion("seeds") }
                catch DeezerRecommendationError.tooManySeeds {}
            }
            try await test("shared cache avoids repeated radio requests") {
                let f = RecommendationFixture(), r = make(f)
                for _ in 0..<2 { _ = try await r.recommend(seeds:[seed()],excludedCatalogueIDs:[]) }
                let paths = await f.paths
                try check(paths.count == 1,"cache")
            }
            try await test("genuine empty response and denial remain different") {
                let empty = try await make(RecommendationFixture(empty:true)).recommend(seeds:[seed()],excludedCatalogueIDs:[])
                try check(empty.isEmpty,"empty")
                let f = RecommendationFixture(deny:"/artist/3/radio"), r = make(f)
                do { _ = try await r.recommend(seeds:[seed(),seed(8,artist:"deezer:artist:3"),seed(7,artist:"deezer:artist:4")],excludedCatalogueIDs:[]); throw RecommendationLabError.assertion("denial") }
                catch DeezerHTTPError.http(403) {}
                let paths = await f.paths
                try check(paths == ["/artist/2/radio","/artist/3/radio"],"stop")
            }
            try await test("cancellation before exchange") {
                let f = RecommendationFixture(), r = make(f)
                let t = Task {
                    withUnsafeCurrentTask { $0?.cancel() }
                    do { _ = try await r.recommend(seeds:[seed()],excludedCatalogueIDs:[]); throw RecommendationLabError.assertion("cancel") }
                    catch is CancellationError {}
                }
                try await t.value
                let paths = await f.paths
                try check(paths.isEmpty,"cancelled")
            }
            print("D5.2C PASS: 10/10 cases")
        } catch { print("D5.2C FAIL \(error)"); exit(1) }
    }
}
