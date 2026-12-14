import Foundation

enum DeezerRecommendationError: Error, Equatable {
    case invalidLimit, tooManySeeds
}

/// A metadata suggestion, not verified recording evidence or playable audio.
struct DeezerRecommendation: Sendable {
    let row: DeezerDetailTrackRow
    let seedArtistID: Int64
    var catalogueID: String { DeezerApolloMapper.id(.track,row.id) }
}

/// D5.2C: no name lookup or second catalogue rematching. Use only primary
/// artist IDs from canonical Deezer seeds. One shared admission/cache owner.
struct DeezerRecommendations: Sendable {
    let client: DeezerUnifiedCatalogue
    static let maxSeeds = 100
    static let maxArtists = 5
    static let pageSize = 20

    private static func rawID(_ key: String, kind: DeezerSearchKind) -> Int64? {
        let prefix = "deezer:\(kind.rawValue):"
        guard key.hasPrefix(prefix) else { return nil }
        let raw = String(key.dropFirst(prefix.count))
        guard let id = Int64(raw), id > 0, String(id) == raw else { return nil }
        return id
    }

    func recommend(seeds: [CatalogTrack], excludedCatalogueIDs: Set<String>,
                   limit: Int = 20, hideExplicit: Bool = false) async throws -> [DeezerRecommendation] {
        guard (1...50).contains(limit) else { throw DeezerRecommendationError.invalidLimit }
        guard seeds.count <= Self.maxSeeds else { throw DeezerRecommendationError.tooManySeeds }
        try Task.checkCancellation()
        var excluded = Set<Int64>()
        for key in excludedCatalogueIDs {
            if let id = Self.rawID(key,kind:.track) { excluded.insert(id) }
        }
        var artistIDs: [Int64] = []
        var seenArtists = Set<Int64>()
        for seed in seeds {
            guard seed.source == .deezer, let id = Self.rawID(seed.id,kind:.track) else { continue }
            excluded.insert(id)
            guard artistIDs.count < Self.maxArtists,
                  let artist = seed.artists.first,
                  let rawArtist = Self.rawID(artist.id,kind:.artist),
                  seenArtists.insert(rawArtist).inserted else { continue }
            artistIDs.append(rawArtist)
        }
        let window = try DeezerPageWindow(limit:Self.pageSize)
        var pages: [DeezerRadioPage] = []
        for id in artistIDs {
            try Task.checkCancellation()
            guard case .radioTracks(let page) = try await client.discover(.artistRadio(id:id),window:window),
                  page.seed == .artist(id) else { throw CatalogError.invalidResponse }
            pages.append(page)
        }
        try Task.checkCancellation()
        // Round robin by provider rank and input seed order. Do not collapse
        // different editions by title or ISRC. A Deezer readable flag relates
        // to its own catalogue/audio, not independent carrier availability.
        var result: [DeezerRecommendation] = []
        for index in 0..<Self.pageSize {
            for page in pages {
                guard page.items.indices.contains(index), case .artist(let id) = page.seed else { continue }
                let row = page.items[index]
                guard !hideExplicit || row.explicitLyrics == false else { continue }
                guard excluded.insert(row.id).inserted else { continue }
                result.append(.init(row:row,seedArtistID:id))
                if result.count == limit { return result }
            }
        }
        return result
    }
}
