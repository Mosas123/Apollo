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


/// Independent, bounded artist-radio sources. A failed secondary route must
/// never discard a valid radio page. Use the shared catalogue/cache only.
struct DeezerArtistRadioSources: Sendable {
    struct Snapshot: Sendable {
        var radio: [DeezerDetailTrackRow] = []
        var top: [DeezerSearchTrack] = []
        var related: [DeezerArtistSearchItem] = []
        var radioAvailable = false
        var relatedAvailable = false
        var radioStatus = "notRequested"
        var topStatus = "notRequested"
        var relatedStatus = "notRequested"
    }

    let client: DeezerUnifiedCatalogue

    func load(artistID: Int64, includeRadio: Bool = true) async -> Snapshot {
        var result = Snapshot()
        guard artistID > 0, let window = try? DeezerPageWindow(limit:20) else { return result }
        if includeRadio, !Task.isCancelled {
            do {
                guard case .radioTracks(let page) = try await request(.artistRadio(id:artistID), window:window),
                      page.seed == .artist(artistID) else { throw CatalogError.invalidResponse }
                result.radio = page.items
                result.radioAvailable = true
                result.radioStatus = "ok:\(page.items.count)"
            } catch { result.radioStatus = Self.status(error) }
        }
        if !Task.isCancelled {
            do {
                guard case .tracks(let page) = try await request(.artistTop(id:artistID), window:window) else {
                    throw CatalogError.invalidResponse
                }
                // Only tracks actually credited to the selected artist.
                result.top = page.items.filter { $0.artist.id == artistID }
                result.topStatus = "ok:\(result.top.count)"
            } catch { result.topStatus = Self.status(error) }
        }
        if !Task.isCancelled {
            do {
                guard case .artists(let page) = try await request(.artistRelated(id:artistID), window:window) else {
                    throw CatalogError.invalidResponse
                }
                result.related = page.items.filter { $0.id != artistID }
                result.relatedAvailable = true
                result.relatedStatus = "ok:\(result.related.count)"
            } catch { result.relatedStatus = Self.status(error) }
        }
        return result
    }

    private func request(_ route: DeezerDiscoveryRoute, window: DeezerPageWindow) async throws -> DeezerUnifiedResult {
        // Shared admission is fail-fast when other app requests occupy it.
        // One bounded retry for contention only; never retry API denials.
        do { return try await client.discover(route,window:window) }
        catch DeezerSearchCacheError.busy {
            try await Task.sleep(for:.milliseconds(150))
            return try await client.discover(route,window:window)
        } catch DeezerSearchCacheError.duplicateInFlight {
            try await Task.sleep(for:.milliseconds(150))
            return try await client.discover(route,window:window)
        }
    }

    private static func status(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let error = error as? DeezerSearchCacheError { return "admission:\(error)" }
        if let error = error as? DeezerHTTPError { return "http:\(error)" }
        if let error = error as? DeezerCatalogPageError { return "api:\(error)" }
        if let error = error as? DeezerSearchParseError { return "parse:\(error)" }
        if let error = error as? DeezerDetailError { return "detail:\(error)" }
        return "failed:\(type(of:error))"
    }
}
