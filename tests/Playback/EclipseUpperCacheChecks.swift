import Foundation

// Minimal queue fixture: the real cache and metadata key are extracted from
// PlaybackManager; only selected-row/network lookup and store revision are mocked.
struct SongItem: Sendable {
    struct Credit: Sendable { let name: String }
    let videoId: String
    let catalogID: String?
    let title: String
    let album: String?
    let duration: Int
    let isrc: String?
    let isExplicit: Bool
    let artists: [Credit]
}
@MainActor
final class MusicAddonsStore {
    static let shared = MusicAddonsStore()
    var configurationRevision: UInt64 = 1
}

@main
struct EclipseUpperCacheChecks {
    static func main() async throws {
        let cache = UpperCacheExtract()
        func result(_ client: String, revision: UInt64? = nil, id: String = "song") -> PlaybackResult {
            PlaybackResult(streamUrl: "https://example.invalid/audio", itag: 0,
                           mimeType: "audio/flac", bitrate: 1000000, audioQuality: "addon-cd",
                           videoId: id, title: nil, author: nil, duration: 180,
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
        let id = "deezer:track:42"
        let canonical = SongItem(videoId: id, catalogID: id, title: "Track",
            album: "Album", duration: 180, isrc: "USABC2400001", isExplicit: false,
            artists: [.init(name: "Artist")])
        let otherCredits = SongItem(videoId: id, catalogID: id, title: "Track",
            album: "Album", duration: 180, isrc: "USABC2400001", isExplicit: false,
            artists: [.init(name: "Other Artist")])
        let wrongID = SongItem(videoId: id, catalogID: "deezer:track:43", title: "Track",
            album: "Album", duration: 180, isrc: "USABC2400001", isExplicit: false,
            artists: [.init(name: "Artist")])
        let canonicalResult = result("addon", revision: 3, id: id)
        await cache.select(canonical)
        await cache.put(canonicalResult, id: id)
        check(await cache.read(id: id) == nil)
        await cache.put(canonicalResult, id: id, song: wrongID)
        check(await cache.read(id: id) == nil)
        await cache.put(canonicalResult, id: id, song: canonical)
        check(await cache.read(id: id) == canonicalResult)
        await cache.select(otherCredits)
        check(await cache.read(id: id) == nil)
        await cache.select(nil)
        check(await cache.read(id: id) == nil)
        await cache.select(canonical)
        check(await cache.read(id: id) == canonicalResult)
        MusicAddonsStore.shared.configurationRevision = 4
        check(await cache.read(id: id) == nil)
        print("ECLIPSE_UPPER_CACHE_RUNTIME_PASS cases=\(count)")
    }
}
