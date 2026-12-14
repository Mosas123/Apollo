import Foundation

enum UnifiedLabFailure: Error { case assertion(String) }
func check(_ value: Bool, _ label: String) throws {
    guard value else { throw UnifiedLabFailure.assertion(label) }
}

actor Recorder {
    private(set) var paths: [String] = []
    func record(_ request: URLRequest) -> Int {
        paths.append(request.url?.absoluteString ?? "")
        return paths.count
    }
}

actor Gate {
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    func hold() async {
        await withCheckedContinuation { continuation in
            release = continuation
            entered = true
            waiter?.resume()
            waiter = nil
        }
    }
    func waitForEntry() async {
        if entered { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func open() { release?.resume(); release = nil }
}

func fixture(_ request: URLRequest) throws -> DeezerHTTPPayload {
    let body: String
    switch request.url?.path {
    case "/search/track": body = #"{"data":[{"id":42,"title":"T","artist":{"id":1,"name":"A"}}],"total":100}"#
    case "/search/album": body = #"{"data":[{"id":42,"title":"A"}],"total":100}"#
    case "/search/artist": body = #"{"data":[{"id":42,"name":"R"}]}"#
    case "/search/playlist": body = #"{"data":[{"id":42,"title":"P"}]}"#
    case "/track/42": body = #"{"id":42,"title":"T","artist":{"id":1,"name":"A"}}"#
    case "/album/42": body = #"{"id":42,"title":"A"}"#
    case "/artist/42": body = #"{"id":42,"name":"R"}"#
    case "/playlist/42": body = #"{"id":42,"title":"P"}"#
    default: throw UnifiedLabFailure.assertion("unexpected route")
    }
    return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(body.utf8))
}

@main struct UnifiedLab {
    @MainActor static func test(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }

    static func main() async {
        do {
            let w = try DeezerPageWindow()
            try await test("all eight typed operations and no collisions") {
                let recorder = Recorder()
                let client = DeezerUnifiedCatalogue { request in
                    _ = await recorder.record(request)
                    return try fixture(request)
                }
                for _ in 0..<2 {
                    guard case .tracks(let t) = try await client.search(.track, query: "x", window: w),
                          case .albums(let a) = try await client.search(.album, query: "x", window: w),
                          case .artists(let r) = try await client.search(.artist, query: "x", window: w),
                          case .playlists(let p) = try await client.search(.playlist, query: "x", window: w),
                          case .track(let td) = try await client.detail(.track, id: 42),
                          case .album(let ad) = try await client.detail(.album, id: 42),
                          case .artist(let rd) = try await client.detail(.artist, id: 42),
                          case .playlist(let pd) = try await client.detail(.playlist, id: 42)
                    else { throw UnifiedLabFailure.assertion("result type") }
                    try check(t.items.first?.id == 42 && a.items.first?.title == "A" && r.items.first?.name == "R" && p.items.first?.title == "P" && td.title == "T" && ad.title == "A" && rd.name == "R" && pd.title == "P", "values")
                }
                let paths = await recorder.paths
                try check(paths.count == 8 && Set(paths).count == 8, "cache hit")
            }
            try await test("offset limit and case preserved in key") {
                let recorder = Recorder()
                let c = DeezerUnifiedCatalogue { request in
                    _ = await recorder.record(request)
                    return try fixture(request)
                }
                _ = try await c.search(.track, query: "x", window: w)
                _ = try await c.search(.track, query: " x ", window: w)
                _ = try await c.search(.track, query: "X", window: w)
                _ = try await c.search(.track, query: "x", window: DeezerPageWindow(offset: 1))
                _ = try await c.search(.track, query: "x", window: DeezerPageWindow(limit: 5))
                let paths = await recorder.paths
                try check(paths.count == 4 && Set(paths).count == 4, "keys")
            }
            try await test("shared LRU across search and detail") {
                let recorder = Recorder()
                let c = DeezerUnifiedCatalogue(exchange: { request in
                    _ = await recorder.record(request)
                    return try fixture(request)
                }, capacity: 2)
                _ = try await c.search(.album, query: "x", window: w)
                _ = try await c.detail(.album, id: 42)
                _ = try await c.search(.album, query: "x", window: w)
                _ = try await c.detail(.artist, id: 42)
                _ = try await c.search(.album, query: "x", window: w)
                _ = try await c.detail(.album, id: 42)
                let paths = await recorder.paths
                try check(paths.count == 4 && paths[1] == paths[3], "LRU")
            }
            try await test("monotonic positive and empty TTL") {
                let now = ContinuousClock().now
                var cache = DeezerUnifiedCache(ttl: .seconds(10), emptyTTL: .seconds(2))
                let entity = try DeezerDetailParser.parse(DeezerArtistDetail.self, data: Data(#"{"id":42,"name":"R"}"#.utf8), expectedID: 42)
                cache.insert(.artist(entity), key: "detail", now: now)
                cache.insert(.tracks(DeezerRoutedPage(items: [], total: 0, nextOffset: nil)), key: "empty", now: now)
                try check(cache.get("empty", now: now.advanced(by: .seconds(1))) != nil, "empty fresh")
                try check(cache.get("empty", now: now.advanced(by: .seconds(2))) == nil, "empty expired")
                try check(cache.get("detail", now: now.advanced(by: .seconds(9))) != nil, "detail fresh")
                try check(cache.get("detail", now: now.advanced(by: .seconds(10))) == nil, "detail expired")
            }
            try await test("disabled cache") {
                let recorder = Recorder()
                let c = DeezerUnifiedCatalogue(exchange: { request in
                    _ = await recorder.record(request)
                    return try fixture(request)
                }, capacity: 0)
                _ = try await c.detail(.artist, id: 42)
                _ = try await c.detail(.artist, id: 42)
                let paths = await recorder.paths
                try check(paths.count == 2, "disabled")
            }
            try await test("shared busy and duplicate admission across routes") {
                let recorder = Recorder(), gate = Gate()
                let c = DeezerUnifiedCatalogue(exchange: { request in
                    if await recorder.record(request) == 1 { await gate.hold() }
                    return try fixture(request)
                }, maxConcurrent: 1)
                let task = Task { try await c.search(.track, query: "x", window: w) }
                await gate.waitForEntry()
                do {
                    do { _ = try await c.search(.track, query: " x ", window: w); throw UnifiedLabFailure.assertion("duplicate accepted") }
                    catch let e as DeezerSearchCacheError { try check(e == .duplicateInFlight, "duplicate") }
                    do { _ = try await c.detail(.artist, id: 42); throw UnifiedLabFailure.assertion("busy accepted") }
                    catch let e as DeezerSearchCacheError { try check(e == .busy, "busy") }
                } catch {
                    await gate.open()
                    _ = try? await task.value
                    throw error
                }
                await gate.open()
                _ = try await task.value
                _ = try await c.detail(.artist, id: 42)
                let paths = await recorder.paths
                try check(paths.count == 2, "admission")
            }
            try await test("cancelled result not cached; shared slot released") {
                let recorder = Recorder(), gate = Gate()
                let c = DeezerUnifiedCatalogue(exchange: { request in
                    if await recorder.record(request) == 1 { await gate.hold() }
                    return try fixture(request)
                }, maxConcurrent: 1)
                let task = Task { try await c.detail(.artist, id: 42) }
                await gate.waitForEntry()
                task.cancel()
                await gate.open()
                do { _ = try await task.value; throw UnifiedLabFailure.assertion("cancel accepted") }
                catch is CancellationError {}
                _ = try await c.search(.track, query: "x", window: w)
                _ = try await c.detail(.artist, id: 42)
                let paths = await recorder.paths
                try check(paths.count == 3, "cancellation")
            }
            try await test("HTTP denial no retry and release") {
                let recorder = Recorder()
                let c = DeezerUnifiedCatalogue(exchange: { request in
                    if await recorder.record(request) == 1 { return DeezerHTTPPayload(status: 403, mimeType: nil, body: Data()) }
                    return try fixture(request)
                }, maxConcurrent: 1)
                do { _ = try await c.detail(.artist, id: 42); throw UnifiedLabFailure.assertion("403 accepted") }
                catch let e as DeezerHTTPError { try check(e == .http(403), "403") }
                let first = await recorder.paths
                try check(first.count == 1, "no retry")
                _ = try await c.search(.album, query: "x", window: w)
                let paths = await recorder.paths
                try check(paths.count == 2, "release")
            }
            try await test("invalid payload not cached") {
                let recorder = Recorder()
                let c = DeezerUnifiedCatalogue { request in
                    if await recorder.record(request) == 1 {
                        return DeezerHTTPPayload(status: 200, mimeType: "application/json", body: Data(#"{"id":43,"name":"wrong"}"#.utf8))
                    }
                    return try fixture(request)
                }
                do { _ = try await c.detail(.artist, id: 42); throw UnifiedLabFailure.assertion("mismatch accepted") }
                catch let e as DeezerDetailError { try check(e == .identityMismatch, "identity") }
                _ = try await c.detail(.artist, id: 42)
                let paths = await recorder.paths
                try check(paths.count == 2, "no invalid cache")
            }
            try await test("invalid request does not call transport") {
                let c = DeezerUnifiedCatalogue { _ in throw UnifiedLabFailure.assertion("unexpected exchange") }
                do { _ = try await c.search(.track, query: " ", window: w); throw UnifiedLabFailure.assertion("query accepted") }
                catch let e as DeezerHTTPError { try check(e == .invalidQuery, "query") }
                do { _ = try await c.detail(.track, id: 0); throw UnifiedLabFailure.assertion("ID accepted") }
                catch let e as DeezerRouteError { try check(e == .invalidID, "ID") }
            }
            print("D1.7 PASS: 10/10 cases")
        } catch {
            print("D1.7 FAIL: \(error)")
            exit(1)
        }
    }
}
