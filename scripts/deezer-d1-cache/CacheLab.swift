import Foundation

enum CacheLabError: Error { case assertion(String), unexpected }
func verify(_ value: Bool, _ label: String) throws {
    guard value else { throw CacheLabError.assertion(label) }
}

actor Counter {
    private(set) var count = 0
    func next() -> Int { count += 1; return count }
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

@main struct CacheLab {
    @MainActor static func run(_ name: String, _ body: @MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    static let trackJSON = #"{"data":[{"id":42,"title":"Example","artist":{"id":1,"name":"Artist"}}]}"#
    static func payload(_ body: String = trackJSON, status: Int = 200) -> DeezerHTTPPayload {
        DeezerHTTPPayload(status: status, mimeType: "application/json", body: Data(body.utf8))
    }
    static func key(_ query: String, limit: Int = 20) throws -> DeezerSearchKey {
        try DeezerSearchKey(query: query, limit: limit)
    }
    static func main() async {
        do {
            let page = try DeezerTrackParser.parse(Data(trackJSON.utf8))
            let empty = try DeezerTrackParser.parse(Data(#"{"data":[]}"#.utf8))
            let now = ContinuousClock().now
            try await run("monotonic TTL boundary") {
                var cache = DeezerPageCache(ttl: .seconds(10))
                let k = try key("one")
                cache.insert(page, for: k, now: now)
                try verify(cache.value(for: k, now: now.advanced(by: .seconds(9))) != nil, "fresh")
                try verify(cache.value(for: k, now: now.advanced(by: .seconds(10))) == nil, "expired")
            }
            try await run("empty result uses shorter TTL") {
                var cache = DeezerPageCache(ttl: .seconds(10), emptyTTL: .seconds(2))
                let k = try key("empty")
                cache.insert(empty, for: k, now: now)
                try verify(cache.value(for: k, now: now.advanced(by: .seconds(1))) != nil, "fresh")
                try verify(cache.value(for: k, now: now.advanced(by: .seconds(2))) == nil, "expired")
            }
            try await run("LRU eviction") {
                var cache = DeezerPageCache(capacity: 2)
                let a = try key("a"), b = try key("b"), c = try key("c")
                cache.insert(page, for: a, now: now)
                cache.insert(page, for: b, now: now)
                _ = cache.value(for: a, now: now)
                cache.insert(page, for: c, now: now)
                try verify(cache.value(for: b, now: now) == nil, "evict b")
                try verify(cache.value(for: a, now: now) != nil && cache.value(for: c, now: now) != nil, "retain a,c")
            }
            try await run("zero capacity and zero TTL") {
                let k = try key("a")
                var disabled = DeezerPageCache(capacity: 0)
                disabled.insert(page, for: k, now: now)
                try verify(disabled.value(for: k, now: now) == nil, "capacity")
                var zero = DeezerPageCache(ttl: .zero)
                zero.insert(page, for: k, now: now)
                try verify(zero.value(for: k, now: now) == nil, "TTL")
            }
            try await run("key normalization and limit separation") {
                let a = try key("  Test  "), b = try key("Test"), c = try key("Test", limit: 5), d = try key("test")
                try verify(a == b && a != c && a != d, "key")
            }
            try await run("warm cache avoids another exchange") {
                let counter = Counter()
                let search = DeezerCachedSearch(client: DeezerTrackHTTPClient { _ in
                    _ = await counter.next()
                    return payload()
                })
                _ = try await search.search(query: "a")
                _ = try await search.search(query: " a ")
                _ = try await search.search(query: "a", limit: 5)
                let count = await counter.count
                try verify(count == 2, "expected 2 calls")
            }
            try await run("errors are not cached and slot released") {
                let counter = Counter()
                let search = DeezerCachedSearch(client: DeezerTrackHTTPClient { _ in
                    let n = await counter.next()
                    return n == 1 ? payload("{}", status: 403) : payload()
                })
                do {
                    _ = try await search.search(query: "a")
                    throw CacheLabError.unexpected
                } catch let error as DeezerHTTPError {
                    try verify(error == .http(403), "403")
                }
                _ = try await search.search(query: "a")
                let count = await counter.count
                try verify(count == 2, "no cache of error")
            }
            try await run("duplicate and busy rejected while active; slot released") {
                let gate = Gate()
                let counter = Counter()
                let search = DeezerCachedSearch(client: DeezerTrackHTTPClient { _ in
                    if await counter.next() == 1 { await gate.hold() }
                    return payload()
                }, maxConcurrent: 1)
                let task = Task { try await search.search(query: "a") }
                await gate.waitForEntry()
                do {
                    do {
                        _ = try await search.search(query: "a")
                        throw CacheLabError.unexpected
                    } catch let e as DeezerSearchCacheError { try verify(e == .duplicateInFlight, "duplicate") }
                    do {
                        _ = try await search.search(query: "b")
                        throw CacheLabError.unexpected
                    } catch let e as DeezerSearchCacheError { try verify(e == .busy, "busy") }
                } catch {
                    await gate.open()
                    _ = try? await task.value
                    throw error
                }
                await gate.open()
                _ = try await task.value
                _ = try await search.search(query: "b")
                let count = await counter.count
                try verify(count == 2, "no rejected exchange")
            }
            try await run("cancelled request not cached") {
                let gate = Gate()
                let counter = Counter()
                let search = DeezerCachedSearch(client: DeezerTrackHTTPClient { _ in
                    if await counter.next() == 1 { await gate.hold() }
                    return payload()
                }, maxConcurrent: 1)
                let task = Task { try await search.search(query: "a") }
                await gate.waitForEntry()
                task.cancel()
                await gate.open()
                do {
                    _ = try await task.value
                    throw CacheLabError.unexpected
                } catch is CancellationError {}
                _ = try await search.search(query: "a")
                let count = await counter.count
                try verify(count == 2, "no cache of cancelled result")
            }
            print("D1.3 PASS: 9/9 cases")
        } catch {
            print("D1.3 FAIL: \(error)")
            exit(1)
        }
    }
}
