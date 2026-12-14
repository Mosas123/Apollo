import Foundation

// Only the unrelated legacy dependencies are replaced. The tested observable
// ExploreViewModel is copied verbatim except its unused ApolloTube import.
@MainActor enum ExploreLegacyProbe {
    static var calls = 0
}
@MainActor struct SpotifyHomeService {
    static let shared = SpotifyHomeService()
    func sections() async throws -> [HomePage.Section] {
        ExploreLegacyProbe.calls += 1
        return []
    }
}
@MainActor enum CombinedDiscoveryService {
    static func appleChartSections() async -> [ExploreSection] {
        ExploreLegacyProbe.calls += 1
        return []
    }
}
@MainActor struct SpotifyCatalogProvider {
    func search(_ query: String, limit: Int) async throws -> CatalogSearchResults {
        ExploreLegacyProbe.calls += 1
        return CatalogSearchResults()
    }
}
enum SpotifyCatalogMapper {
    static func song(from value: CatalogTrack) -> SongItem { fatalError("legacy mapping") }
    static func album(from value: CatalogAlbum) -> AlbumItem { fatalError("legacy mapping") }
    static func artist(from value: CatalogArtist) -> ArtistItem { fatalError("legacy mapping") }
    static func playlist(from value: CatalogPlaylist) -> PlaylistItem { fatalError("legacy mapping") }
}
enum Log {
    struct Logger: Sendable { func error(_ message: String) {} }
    static let explore = Logger()
}
