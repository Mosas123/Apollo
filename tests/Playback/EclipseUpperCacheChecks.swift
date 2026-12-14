import Foundation

@MainActor
final class MusicAddonsStore {
    static let shared = MusicAddonsStore()
    var configurationRevision: UInt64 = 1
}

@main
struct EclipseUpperCacheChecks {
    static func main() async throws {
        let cache = UpperCacheExtract()
        func result(_ client: String, revision: UInt64? = nil) -> PlaybackResult {
            PlaybackResult(streamUrl: "https://example.invalid/audio", itag: 0,
                           mimeType: "audio/flac", bitrate: 1000000, audioQuality: "addon-cd",
                           videoId: "song", title: nil, author: nil, duration: 180,
                           expiresInSeconds: 120, clientName: client, musicVideoType: nil,
                           hasVideoContent: false, muxedStreamUrl: nil, loudnessDb: nil,
                           addonConfigurationRevision: revision)
        }
        var count = 0
        func check(_ value: Bool) { precondition(value); count += 1 }
        let current = result("addon", revision: 1)
        await cache.put(current, id: "song")
        check(await cache.read(id: "song") == current)
        MusicAddonsStore.shared.configurationRevision = 2
        check(await cache.read(id: "song") == nil)
        await cache.put(current, id: "song")
        check(await cache.read(id: "song") == nil)
        let new = result("addon", revision: 2)
        await cache.put(new, id: "song")
        check(await cache.read(id: "song") == new)
        await cache.put(result("addon"), id: "legacy")
        check(await cache.read(id: "legacy") == nil)
        let ordinary = result("jiosaavn")
        await cache.put(ordinary, id: "ordinary")
        MusicAddonsStore.shared.configurationRevision = 3
        check(await cache.read(id: "ordinary") == ordinary)
        let encoded = try JSONEncoder().encode(new)
        check(try JSONDecoder().decode(PlaybackResult.self, from: encoded) == new)
        var object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        object.removeValue(forKey: "addonConfigurationRevision")
        let legacy = try JSONDecoder().decode(PlaybackResult.self, from: JSONSerialization.data(withJSONObject: object))
        check(legacy.addonConfigurationRevision == nil)
        await cache.put(legacy, id: "decodedLegacy")
        check(await cache.read(id: "decodedLegacy") == nil)
        print("ECLIPSE_UPPER_CACHE_RUNTIME_PASS cases=\(count)")
    }
}
