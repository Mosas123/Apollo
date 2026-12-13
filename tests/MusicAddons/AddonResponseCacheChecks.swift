import Foundation

@main
struct AddonResponseCacheChecks {
    static func main() async throws {
        let cache = AddonResponseCache()
        let eight = Data(repeating: 1, count: 8 * 1024 * 1024)
        let four = Data(repeating: 2, count: 4 * 1024 * 1024)
        await cache.store(eight, for: "old")
        try await Task.sleep(for: .milliseconds(2))
        await cache.store(eight, for: "new")
        try await Task.sleep(for: .milliseconds(2))
        await cache.store(four, for: "third")
        let old = await cache.data(for: "old")
        let new = await cache.data(for: "new")
        let third = await cache.data(for: "third")
        precondition(old == nil && new == eight && third == four)
        await cache.store(four, for: "new")
        await cache.store(eight, for: "fourth")
        let replacement = await cache.data(for: "new")
        let retained = await cache.data(for: "third")
        let fourth = await cache.data(for: "fourth")
        precondition(replacement == four && retained == four && fourth == eight)
        await cache.store(Data(count: 16 * 1024 * 1024 + 1), for: "oversize")
        let oversized = await cache.data(for: "oversize")
        precondition(oversized == nil)
        let small = AddonResponseCache()
        for i in 0..<65 {
            await small.store(Data([UInt8(i)]), for: String(i))
        }
        var count = 0
        for i in 0..<65 {
            if await small.data(for: String(i)) != nil { count += 1 }
        }
        precondition(count == 64)
        print("ADDON_RESPONSE_CACHE_PASS byteBudget replacement oversize entryBudget")
    }
}
