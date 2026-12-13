import Foundation

@MainActor
private final class Hold {
    var calls = 0
    var cancelled = false
    private var continuation: CheckedContinuation<Void, Never>?
    func run() async -> Int? {
        calls += 1
        await withCheckedContinuation { continuation = $0 }
        cancelled = Task.isCancelled
        return 42
    }
    func release() { continuation?.resume(); continuation = nil }
}

@main
@MainActor
struct SpotifySharedLookupChecks {
    static func wait(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    enum Failure: Error { case timeout }
    static func main() async throws {
        for _ in 0..<32 {
            let lookup = SpotifySharedLookup<Int>()
            let hold = Hold()
            let a = Task { await lookup.resolve(id: "track") { await hold.run() } }
            try await wait { hold.calls == 1 }
            let b = Task { await lookup.resolve(id: "track") { await hold.run() } }
            try await wait { lookup.consumerCount(for: "track") == 2 }
            a.cancel()
            let cancelled = await a.value
            precondition(cancelled == nil && lookup.consumerCount(for: "track") == 1)
            hold.release()
            let survivor = await b.value
            precondition(survivor == 42 && hold.calls == 1 && !hold.cancelled)
            precondition(lookup.consumerCount(for: "track") == 0)

            let old = Hold()
            let obsolete = Task { await lookup.resolve(id: "track") { await old.run() } }
            try await wait { old.calls == 1 }
            lookup.invalidateAll()
            let discarded = await obsolete.value
            precondition(discarded == nil)
            let fresh = Hold()
            let replacement = Task { await lookup.resolve(id: "track") { await fresh.run() } }
            try await wait { fresh.calls == 1 }
            old.release()
            try await wait { old.cancelled }
            precondition(lookup.consumerCount(for: "track") == 1)
            fresh.release()
            let accepted = await replacement.value
            precondition(accepted == 42)

            let last = Hold()
            let alone = Task { await lookup.resolve(id: "track") { await last.run() } }
            try await wait { last.calls == 1 }
            alone.cancel()
            let abandoned = await alone.value
            precondition(abandoned == nil && lookup.consumerCount(for: "track") == 0)
            last.release()
            try await wait { last.cancelled }
        }
        print("SPOTIFY_SHARED_LOOKUP_PASS rounds=32")
    }
}
