import Foundation

enum ExploreDispatchError: Error { case assertion(String) }

actor ExploreFixture {
    private(set) var paths: [String] = []
    let deny: String?
    let empty: Bool
    let delay: Bool
    init(deny: String? = nil, empty: Bool = false, delay: Bool = false) {
        self.deny = deny; self.empty = empty; self.delay = delay
    }
    func exchange(_ request: URLRequest) async throws -> DeezerHTTPPayload {
        let path = request.url?.path ?? ""
        paths.append(path)
        if delay { try await Task.sleep(for: .milliseconds(40)) }
        if path == deny {
            return .init(status:403,mimeType:"application/json",body:Data("{}".utf8))
        }
        let body: String
        if empty { body = #"{"data":[],"total":0}"# }
        else {
            switch path {
            case "/chart/0/tracks": body = #"{"data":[{"id":9,"title":"Track","artist":{"id":2,"name":"Artist"}}],"total":1}"#
            case "/chart/0/artists": body = #"{"data":[{"id":2,"name":"Artist"}],"total":1}"#
            case "/genre": body = #"{"data":[{"id":0,"name":"Tous"},{"id":116,"name":"Rap/Hip Hop"}]}"#
            case "/editorial/0/releases": body = #"{"data":[{"id":80,"title":"Release"}],"total":1}"#
            case "/chart/0/albums","/chart/0/playlists","/editorial/0/selection": body = #"{"data":[],"total":0}"#
            default: throw ExploreDispatchError.assertion("unexpected "+path)
            }
        }
        return .init(status:200,mimeType:"application/json",body:Data(body.utf8))
    }
}

@main struct ExploreDispatchLab {
    @MainActor static func make(_ f: ExploreFixture) -> ExploreViewModel {
        .init(deezerDiscovery: .init(client: DeezerUnifiedCatalogue { try await f.exchange($0) }))
    }
    @MainActor static func check(_ ok: Bool,_ label: String) throws {
        guard ok else { throw ExploreDispatchError.assertion(label) }
    }
    @MainActor static func test(_ name: String,_ body: @MainActor () async throws -> Void) async throws {
        do { try await body(); print("PASS \(name)") }
        catch { print("FAIL \(name): \(error)"); throw error }
    }
    @MainActor static func main() async {
        do {
            try await test("actual Explore view model dispatches injected Deezer and preserves IDs") {
                let f = ExploreFixture(), vm = make(f)
                await vm.refresh()
                try check(vm.phase == .loaded && vm.error == nil,"phase")
                try check(vm.sections.map(\.title) == ["Top tracks","Top artists","Genres","New releases"],"shelves")
                try check(vm.sections.first?.items.first?.id == "deezer:track:9","canonical")
                try check(vm.sections[2].moods.first?.params == "deezer:genre:116","genre")
                try check(ExploreLegacyProbe.calls == 0,"no legacy")
            }
            try await test("empty responses are empty phase, not failure") {
                let vm = make(ExploreFixture(empty:true))
                await vm.refresh()
                try check(vm.phase == .empty && vm.sections.isEmpty && vm.error == nil,"empty")
            }
            try await test("initial denial remains failed and no fallback") {
                let f = ExploreFixture(deny:"/chart/0/tracks"), vm = make(f)
                await vm.refresh()
                try check(vm.phase == .failed && vm.sections.isEmpty && vm.error != nil,"denial")
                let paths = await f.paths
                try check(paths == ["/chart/0/tracks"] && ExploreLegacyProbe.calls == 0,"stop")
            }
            try await test("late denial keeps already loaded sections and error") {
                let f = ExploreFixture(deny:"/editorial/0/releases"), vm = make(f)
                await vm.refresh()
                try check(vm.phase == .loaded && vm.sections.map(\.title) == ["Top tracks","Top artists","Genres"] && vm.error != nil,"partial")
                let paths = await f.paths
                try check(paths.last == "/editorial/0/releases" && ExploreLegacyProbe.calls == 0,"no fallback")
            }
            try await test("success refresh replaces shelves without duplicating and reuses cache") {
                let f = ExploreFixture(), vm = make(f)
                await vm.refresh()
                await vm.refresh()
                let paths = await f.paths
                try check(paths.count == 7 && vm.sections.count == 4 && vm.error == nil,"refresh")
            }
            try await test("refresh while loading is serialized and first shelf visible progressively") {
                let f = ExploreFixture(delay:true), vm = make(f)
                let t = Task { @MainActor in await vm.refresh() }
                // Poll only for deterministic progress; deadline bounds test.
                for _ in 0..<200 {
                    if vm.phase == .loaded && vm.sections.count == 1 { break }
                    try await Task.sleep(for:.milliseconds(2))
                }
                let partial = vm.phase == .loaded && vm.sections.count == 1
                await vm.refresh()
                await t.value
                let paths = await f.paths
                try check(partial && paths.count == 7 && vm.sections.count == 4,"progress/serialization")
            }
            try await test("cancelled request does not report failure or publish stale rows") {
                let f = ExploreFixture(delay:true), vm = make(f)
                let t = Task { @MainActor in await vm.refresh() }
                for _ in 0..<200 {
                    if !(await f.paths).isEmpty { break }
                    try await Task.sleep(for:.milliseconds(2))
                }
                t.cancel()
                await t.value
                try check(vm.phase == .idle && vm.sections.isEmpty && vm.error == nil,"cancel")
            }
            try await test("default initializer fails closed without legacy requests") {
                let vm = ExploreViewModel()
                await vm.refresh()
                try check(ExploreLegacyProbe.calls == 0 && vm.phase == .failed && vm.error != nil,"no legacy")
            }
            print("D5.3C.1 PASS: 8/8 actual Explore view-model groups")
        } catch { print("D5.3C.1 FAIL \(error)"); exit(1) }
    }
}
