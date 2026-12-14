import Foundation

// D1.10: catalogue IDs are not playback IDs. Preserve persisted values exactly;
// do not infer an alias or strip a namespace to feed another provider.
enum ApolloCatalogueProvider: String, Sendable {
    case spotify, deezer
}

enum ApolloCatalogueKind: String, CaseIterable, Sendable {
    case track, album, artist, playlist, podcast, audiobook, episode, chapter
    var isMusic: Bool {
        switch self {
        case .track, .album, .artist, .playlist: return true
        default: return false
        }
    }
}

struct ApolloQualifiedCatalogueID: Hashable, Sendable {
    let provider: ApolloCatalogueProvider
    let kind: ApolloCatalogueKind
    let rawID: String

    var storageKey: String { "\(provider.rawValue):\(kind.rawValue):\(rawID)" }

    init?(provider: ApolloCatalogueProvider, kind: ApolloCatalogueKind, rawID: String) {
        guard !rawID.isEmpty, rawID.utf8.count <= 128 else { return nil }
        switch provider {
        case .deezer:
            guard kind.isMusic, rawID.utf8.allSatisfy({ (48...57).contains($0) }),
                  let numeric = Int64(rawID), numeric > 0, String(numeric) == rawID else { return nil }
        case .spotify:
            // Existing Spotify IDs are base62. Never rewrite rejected legacy values.
            guard rawID.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
            }) else { return nil }
        }
        self.provider = provider
        self.kind = kind
        self.rawID = rawID
    }

    init?(storageKey: String) {
        let pieces = storageKey.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count == 3,
              let provider = ApolloCatalogueProvider(rawValue: String(pieces[0])),
              let kind = ApolloCatalogueKind(rawValue: String(pieces[1])) else { return nil }
        self.init(provider: provider, kind: kind, rawID: String(pieces[2]))
    }
}

enum ApolloIdentityRoute: Equatable, Sendable {
    case catalogue(ApolloQualifiedCatalogueID)
    case externalPlayback(MusicCatalogID)
    case unqualified(String)
    case unsupported(String)
    case missing

    static func classify(_ value: String?) -> Self {
        guard let value, !value.isEmpty else { return .missing }
        guard value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return .unsupported(value)
        }
        if let id = ApolloQualifiedCatalogueID(storageKey: value) { return .catalogue(id) }
        if value.hasPrefix("spotify:") || value.hasPrefix("deezer:") { return .unsupported(value) }
        if let playback = MusicCatalogID(storageKey: value) { return .externalPlayback(playback) }
        // Unknown prefixes cannot silently fall through into YouTube transport.
        return value.contains(":") ? .unsupported(value) : .unqualified(value)
    }

    // A catalogue ID requires resolution; it is never a playable stream by itself.
    var requiresCatalogueResolution: Bool {
        if case .catalogue(let id) = self { return id.kind == .track }
        return false
    }

    func catalogueID(expected kind: ApolloCatalogueKind) -> ApolloQualifiedCatalogueID? {
        guard case .catalogue(let id) = self, id.kind == kind else { return nil }
        return id
    }
}
