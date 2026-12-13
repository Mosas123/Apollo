import Foundation

@main
struct SpotifyCarrierCacheChecks {
    static func main() {
        let now = ContinuousClock().now
        var cache = SpotifyCarrierCache<Int>(limit: 2, ttl: .seconds(300))
        cache.store(1, for: "a", now: now)
        cache.store(2, for: "b", now: now)
        precondition(cache.value(for: "a", now: now) == 1)
        cache.store(3, for: "c", now: now)
        precondition(cache.value(for: "a", now: now) == nil)
        precondition(cache.value(for: "b", now: now) == 2)
        cache.store(4, for: "b", now: now + .seconds(1))
        precondition(cache.value(for: "b", now: now + .seconds(300)) == 4)
        precondition(cache.value(for: "c", now: now + .seconds(300)) == nil)
        precondition(cache.value(for: "b", now: now + .seconds(301)) == nil)
        cache.store(5, for: "a", now: now + .seconds(302))
        cache.removeAll()
        precondition(cache.value(for: "a", now: now + .seconds(302)) == nil)

        var full = SpotifyCarrierCache<Int>()
        for i in 0..<513 { full.store(i, for: String(i), now: now) }
        precondition(full.value(for: "0", now: now) == nil)
        for i in 1..<513 { precondition(full.value(for: String(i), now: now) == i) }
        print("SPOTIFY_CARRIER_CACHE_PASS expiry replacement FIFO invalidation capacity")
    }
}
