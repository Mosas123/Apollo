import Foundation

/// The clean catalogue boundary. Capability evidence is separate from transport,
/// and fixture support must never be mistaken for authorized production access.
enum DeezerCatalogueCapability: String, CaseIterable, Hashable, Sendable {
    case searchTracks, searchAlbums, searchArtists, searchPlaylists
    case trackDetail, albumDetail, artistDetail, playlistDetail
    case advancedSearch, isrcLookup, upcLookup
    case charts, editorial, genres, artistTop, discography, relatedArtists
    case artistPlaylists, albumTracks, playlistTracks, radio, advancedMetadata
    case podcasts
}

enum DeezerCapabilityEvidence: Equatable, Sendable {
    case planned
    case fixtureTested
    case unavailable
}

enum DeezerCataloguePolicy {
    static func evidence(for capability: DeezerCatalogueCapability) -> DeezerCapabilityEvidence {
        switch capability {
        case .searchTracks, .searchAlbums, .searchArtists, .searchPlaylists,
             .trackDetail, .albumDetail, .artistDetail, .playlistDetail,
             .advancedSearch, .isrcLookup, .upcLookup:
            return .fixtureTested
        case .charts, .editorial,
             .genres, .artistTop, .discography, .relatedArtists, .artistPlaylists,
             .albumTracks, .playlistTracks, .radio, .advancedMetadata, .podcasts:
            return .planned
        }
    }

    // Deliberately fail closed until D0 authorization and native endpoint
    // validation are recorded. No user defaults, hidden remote toggle or fallback.
    static func allowsLiveAccess(to capability: DeezerCatalogueCapability) -> Bool {
        false
    }

    static func allowsFixtureAccess(to capability: DeezerCatalogueCapability) -> Bool {
        evidence(for: capability) == .fixtureTested
    }
}

/// Entry point for the future catalogue composition. Not yet called by any UI.
/// The application cannot obtain a live Deezer provider from this boundary.
enum DeezerCatalogueComposition {
    static func liveSearchProvider() throws -> any CatalogSearching {
        throw CatalogError.unsupported
    }
}
