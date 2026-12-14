import Foundation

struct MusicAddonManifest: Sendable, Codable, Equatable {
    let id: String
}

@main
struct EclipseConfigurationCacheChecks {
    static func main() async {
        let url = URL(string: "https://example.invalid/manifest.json")!
        var original = MusicAddonInstallation(manifestURL: url, manifest: .init(id: "test"), isEnabled: true)
        original.runtimeConfigurationRevision = 1
        var current = original
        current.runtimeConfigurationRevision = 2
        let oldKey = original.cacheNamespace + "|search"
        let newKey = current.cacheNamespace + "|search"
        var count = 0
        func check(_ condition: Bool) { precondition(condition); count += 1 }
        check(original.key == current.key)
        check(original.cacheNamespace != current.cacheNamespace)
        check(original != current)
        let response = AddonResponseCache()
        await response.store(Data([1]), for: oldKey)
        check(await response.data(for: newKey) == nil)
        await response.store(Data([2]), for: newKey)
        await response.store(Data([3]), for: oldKey)
        check(await response.data(for: newKey) == Data([2]))
        check(await response.data(for: oldKey) == Data([3]))
        let albums = AddonAlbumCache()
        func track(_ id: String) -> AddonTrack {
            .init(installationKey: original.key, type: "track", id: id, title: "Example", poster: nil, detail: nil)
        }
        await albums.store([track("old")], for: oldKey)
        check(await albums.get(newKey) == nil)
        await albums.store([track("new")], for: newKey)
        await albums.store([track("late")], for: oldKey)
        check(await albums.get(newKey)?.first?.id == "new")
        check(await albums.get(oldKey)?.first?.id == "late")
        let legacy = try! JSONDecoder().decode(MusicAddonInstallation.self, from: JSONEncoder().encode(MusicAddonInstallation(manifestURL: url, manifest: .init(id: "test"), isEnabled: true)))
        check(legacy.runtimeConfigurationRevision == nil)
        check(legacy.cacheNamespace != current.cacheNamespace)
        print("ECLIPSE_CONFIGURATION_CACHE_PASS cases=\(count)")
    }
}
