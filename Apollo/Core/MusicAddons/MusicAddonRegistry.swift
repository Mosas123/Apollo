import Foundation

struct MusicAddonInstallation: Sendable, Codable, Equatable {
    let manifestURL: URL
    var manifest: MusicAddonManifest
    var isEnabled: Bool
    /// Explicit opt-in for a self-hosted addon on the local network. Nil/false
    /// for every entry created before this flag existed.
    var allowsLocalNetwork: Bool? = nil

    var key: String { "\(manifestURL.absoluteString)#\(manifest.id)" }
    var permitsLocalNetwork: Bool { allowsLocalNetwork == true }

    // Set on store snapshots only; optional for backward-compatible decoding.
    var runtimeConfigurationRevision: UInt64? = nil
    var cacheNamespace: String {
        "\(runtimeConfigurationRevision ?? 0)|\(key.utf8.count):\(key)"
    }
}

/// Pure in-memory state machine. In a later PR a settings UI/persistence layer
/// may use it, but an addon can never execute code or make network requests here.
struct MusicAddonRegistry: Sendable {
    private(set) var installations: [MusicAddonInstallation] = []

    /// Re-adds a previously validated installation without re-parsing it
    /// (Stremio manifests don't round-trip through a JSON re-encode).
    mutating func restore(_ installation: MusicAddonInstallation) {
        guard installations.count < Self.maxInstalled,
              !installation.manifest.capabilities.isEmpty,
              !installation.manifest.id.isEmpty,
              !installation.manifest.name.isEmpty,
              !installations.contains(where: { $0.key == installation.key }) else { return }
        installations.append(installation)
    }
    static let maxInstalled = 30

    mutating func install(data: Data, from url: URL, allowsLocalNetwork: Bool = false) throws {
        let package = try MusicAddonPackage.parse(
            data,
            from: url,
            allowsLocalNetwork: allowsLocalNetwork
        )
        guard !installations.contains(where: { $0.key == package.installationKey }) else {
            throw MusicAddonError.alreadyInstalled
        }
        guard installations.count < Self.maxInstalled else { throw MusicAddonError.tooManyAddons }
        installations.append(MusicAddonInstallation(
            manifestURL: package.manifestURL,
            manifest: package.manifest,
            isEnabled: false, // require explicit opt-in to remote providers
            allowsLocalNetwork: allowsLocalNetwork
        ))
    }

    mutating func update(data: Data, from url: URL, allowsLocalNetwork: Bool = false) throws {
        let candidate = try MusicAddonPackage.parse(
            data,
            from: url,
            allowsLocalNetwork: allowsLocalNetwork
        )
        guard let index = installations.firstIndex(where: { $0.key == candidate.installationKey }) else {
            throw MusicAddonError.notInstalled
        }
        let oldCapabilities = Set(installations[index].manifest.capabilities)
        let newCapabilities = Set(candidate.manifest.capabilities)
        guard newCapabilities.isSubset(of: oldCapabilities) else {
            throw MusicAddonError.requiresCapabilityApproval
        }
        installations[index].manifest = candidate.manifest
    }

    mutating func setAllowsLocalNetwork(_ allowed: Bool, for key: String) throws {
        guard let index = installations.firstIndex(where: { $0.key == key }) else {
            throw MusicAddonError.notInstalled
        }
        installations[index].allowsLocalNetwork = allowed
    }

    mutating func setEnabled(_ enabled: Bool, for key: String) throws {
        guard let index = installations.firstIndex(where: { $0.key == key }) else {
            throw MusicAddonError.notInstalled
        }
        installations[index].isEnabled = enabled
    }

    /// Reorder only; no provider requests and no capability changes.
    mutating func move(from source: Int, to target: Int) {
        guard installations.indices.contains(source),
              installations.indices.contains(target),
              source != target else { return }
        let entry = installations.remove(at: source)
        installations.insert(entry, at: target)
    }

    mutating func remove(key: String) throws {
        guard let index = installations.firstIndex(where: { $0.key == key }) else {
            throw MusicAddonError.notInstalled
        }
        installations.remove(at: index)
    }
}
