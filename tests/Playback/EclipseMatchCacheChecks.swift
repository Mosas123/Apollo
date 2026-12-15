import Foundation

@main
struct EclipseMatchCacheChecks {
    static func main() async {
        let cache = AddonMatchCache()
        let wall = Date(timeIntervalSince1970: 100000)
        let mono = ContinuousClock().now
        func match(_ id: String, expiry: TimeInterval? = nil, encrypted: Bool = false) -> AddonSourceResolver.Match {
            .init(track: .init(installationKey: "fixture", type: "track", id: id,
                               title: "Example", poster: nil, detail: nil),
                  stream: .init(kind: .url(URL(string: "https://example.invalid/audio")!),
                                mimeType: "audio/flac", bitrate: 1000000, qualityTier: "Lossless",
                                isEncrypted: encrypted, expiresAt: expiry.map { wall.addingTimeInterval($0) }))
        }
        var checks = 0
        func check(_ condition: Bool) { precondition(condition); checks += 1 }
        func get(_ key: String, age: Int = 0, offset: TimeInterval = 0) async -> AddonSourceResolver.Match? {
            await cache.get(key, now: wall.addingTimeInterval(offset), monotonicNow: mono.advanced(by: .seconds(age)))
        }
        check(await get("missing") == nil)
        await cache.store(match("a"), for: "a", now: wall, monotonicNow: mono)
        check(await get("a", age: 239)?.track.id == "a")
        check(await get("a", age: 239, offset: -1000)?.track.id == "a")
        check(await get("a", age: 240, offset: -1000) == nil)
        check(await get("a") == nil)
        await cache.store(match("b", expiry: 20), for: "b", now: wall, monotonicNow: mono)
        check(await get("b", age: 14, offset: 14) != nil)
        check(await get("b", age: 15, offset: 15) == nil)
        // The replay can renew the provider ID, not reuse the expired URL.
        check(await cache.recentTrack("b", monotonicNow: mono.advanced(by: .seconds(254)))?.id == "b")
        check(await cache.recentTrack("b|different-config", monotonicNow: mono.advanced(by: .seconds(254))) == nil)
        check(await cache.recentTrack("b", monotonicNow: mono.advanced(by: .seconds(600))) == nil)
        await cache.store(match("expired", expiry: 0), for: "expired", now: wall, monotonicNow: mono)
        check(await get("expired") == nil)
        await cache.store(match("near", expiry: 5), for: "near", now: wall, monotonicNow: mono)
        check(await get("near") == nil)
        await cache.store(match("encrypted", encrypted: true), for: "encrypted", now: wall, monotonicNow: mono)
        check(await get("encrypted") == nil)
        check(await cache.recentTrack("encrypted", monotonicNow: mono) == nil)
        await cache.store(match("future"), for: "future", now: wall, monotonicNow: mono)
        check(await get("future", age: -1) == nil)
        for i in 0..<200 {
            await cache.store(match(String(i)), for: String(i), now: wall,
                              monotonicNow: mono.advanced(by: .milliseconds(i)))
        }
        await cache.store(match("replacement"), for: "199", now: wall, monotonicNow: mono.advanced(by: .seconds(1)))
        check(await get("0", age: 1) != nil)
        check(await get("199", age: 1)?.track.id == "replacement")
        await cache.store(match("new"), for: "new", now: wall, monotonicNow: mono.advanced(by: .seconds(2)))
        check(await get("0", age: 2) == nil)
        check(await get("1", age: 2) != nil)
        check(await get("new", age: 2)?.track.id == "new")
        print("ECLIPSE_MATCH_CACHE_RUNTIME_PASS cases=\(checks)")
    }
}
