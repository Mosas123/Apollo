import Foundation

// D2.2: documented public discovery routes, fixture-only until D0.
enum DeezerDiscoveryRoute: Sendable {
    case chart(genreID: Int64, kind: DeezerSearchKind)
    case genres
    case genre(id: Int64)
    case genreArtists(id: Int64)
    case editorials
    case editorialSelection(id: Int64)
    case editorialReleases(id: Int64)
    case editorialChart(id: Int64)
    case artistTop(id: Int64)
    case artistAlbums(id: Int64)
    case artistRelated(id: Int64)
    case artistPlaylists(id: Int64)
    case albumTracks(id: Int64)
    case playlistTracks(id: Int64)
    case artistRadio(id: Int64)
    case genreRadios(id: Int64)
    case station(id: Int64)
    case stationTracks(id: Int64)
    case podcastChart(genreID: Int64)
    case podcast(id: Int64)
    case podcastEpisodes(id: Int64)
    case episode(id: Int64)

    func request(window: DeezerPageWindow) throws -> URLRequest {
        let path: String
        switch self {
        case .chart(let id, let kind):
            guard id >= 0 else { throw DeezerRouteError.invalidID }
            path = "/chart/\(id)/\(kind.rawValue)s"
        case .genres:
            path = "/genre"
        case .genre(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/genre/\(id)"
        case .genreArtists(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/genre/\(id)/artists"
        case .editorials:
            path = "/editorial"
        case .editorialSelection(let id):
            guard id >= 0 else { throw DeezerRouteError.invalidID }
            path = "/editorial/\(id)/selection"
        case .editorialReleases(let id):
            guard id >= 0 else { throw DeezerRouteError.invalidID }
            path = "/editorial/\(id)/releases"
        case .editorialChart(let id):
            guard id >= 0 else { throw DeezerRouteError.invalidID }
            path = "/editorial/\(id)/charts"
        case .artistTop(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/artist/\(id)/top"
        case .artistAlbums(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/artist/\(id)/albums"
        case .artistRelated(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/artist/\(id)/related"
        case .artistPlaylists(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/artist/\(id)/playlists"
        case .albumTracks(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/album/\(id)/tracks"
        case .playlistTracks(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/playlist/\(id)/tracks"
        case .artistRadio(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/artist/\(id)/radio"
        case .genreRadios(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/genre/\(id)/radios"
        case .station(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/radio/\(id)"
        case .stationTracks(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/radio/\(id)/tracks"
        case .podcastChart(let id):
            guard id >= 0 else { throw DeezerRouteError.invalidID }
            path = "/chart/\(id)/podcasts"
        case .podcast(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/podcast/\(id)"
        case .podcastEpisodes(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/podcast/\(id)/episodes"
        case .episode(let id):
            guard id > 0 else { throw DeezerRouteError.invalidID }
            path = "/episode/\(id)"
        }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.deezer.com"
        parts.path = path
        switch self {
        // The documented genre directory/artist lists are not paginated.
        // Do not silently pretend that the caller's page size is enforced.
        case .genres, .genre, .genreArtists, .editorialChart, .genreRadios, .station, .stationTracks, .podcast, .episode:
            guard window.offset == 0 else { throw DeezerRouteError.invalidOffset }
        case .artistRadio:
            guard window.offset == 0 else { throw DeezerRouteError.invalidOffset }
            parts.queryItems = [URLQueryItem(name: "limit", value: String(window.limit))]
        default:
            parts.queryItems = [URLQueryItem(name: "limit", value: String(window.limit))]
            if window.offset > 0 {
                parts.queryItems?.append(URLQueryItem(name: "index", value: String(window.offset)))
            }
        }
        guard let url = parts.url else { throw DeezerHTTPError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}

// Genre and editorial IDs belong to different namespaces. Even equal numeric
// values do not establish that a genre has a corresponding editorial.
struct DeezerGenreItem: DeezerCatalogEntity {
    static let kind = "genre"
    let id: Int64
    let name: String
    let picture: String?
    let pictureSmall: String?
    let pictureMedium: String?
    let pictureBig: String?
    let pictureXL: String?
    var displayName: String { name }
    var validIdentity: Bool { id >= 0 && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isAllGenres: Bool { id == 0 }
    enum CodingKeys: String, CodingKey {
        case id, name, picture
        case pictureSmall = "picture_small", pictureMedium = "picture_medium"
        case pictureBig = "picture_big", pictureXL = "picture_xl"
    }
}

enum DeezerExploreScope: Hashable, Sendable {
    case genre(Int64)
    case editorial(Int64)

    var storageKey: String {
        switch self {
        case .genre(let id): return "deezer:genre:\(id)"
        case .editorial(let id): return "deezer:editorial:\(id)"
        }
    }

    func highlights() throws -> [DeezerDiscoveryRoute] {
        switch self {
        case .genre(let id):
            guard id >= 0 else { throw DeezerRouteError.invalidID }
            return DeezerSearchKind.allCases.map { .chart(genreID: id, kind: $0) }
        case .editorial(let id):
            guard id >= 0 else { throw DeezerRouteError.invalidID }
            return [.editorialChart(id: id), .editorialSelection(id: id), .editorialReleases(id: id)]
        }
    }
}

struct DeezerEditorialItem: DeezerCatalogEntity {
    static let kind = "editorial"
    let id: Int64
    let name: String
    let pictureXL: String?
    var displayName: String { name }
    var validIdentity: Bool { id >= 0 && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    enum CodingKeys: String, CodingKey {
        case id, name
        case pictureXL = "picture_xl"
    }
}

struct DeezerEditorialChart: Sendable {
    let tracks: [DeezerSearchTrack]
    let albums: [DeezerAlbumSearchItem]
    let artists: [DeezerArtistSearchItem]
    let playlists: [DeezerPlaylistSearchItem]

    var isEmpty: Bool { tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty }
}

enum DeezerTrackRelation: Hashable, Sendable {
    case album(Int64)
    case playlist(Int64)
}

// A relation is not a track identity: duplicate recordings can occupy distinct
// playlist positions. Do not deduplicate, sort, or infer missing artist/album.
struct DeezerRelationTrackPage: Sendable {
    let parent: DeezerTrackRelation
    let offset: Int
    let items: [DeezerDetailTrackRow]
    let total: Int?
    let nextOffset: Int?
    let reachedOffsetBound: Bool
}

enum DeezerRelationParser {
    private struct APIEnvelope: Decodable {
        struct APIError: Decodable { let code: Int? }
        let error: APIError
    }

    static func tracks(data: Data, parent: DeezerTrackRelation, window: DeezerPageWindow) throws -> DeezerRelationTrackPage {
        guard data.count <= DeezerHTTPPolicy.maxBytes else { throw DeezerHTTPError.oversized }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeezerDetailError.malformed
        }
        if root.keys.contains("error") {
            guard let envelope = try? JSONDecoder().decode(APIEnvelope.self, from: data) else {
                throw DeezerDetailError.malformed
            }
            throw DeezerDetailError.api(code: envelope.error.code)
        }
        guard let page = try? JSONDecoder().decode(DeezerDetailTrackList.self, from: data) else {
            throw DeezerDetailError.malformed
        }
        guard page.valid else { throw DeezerDetailError.invalidEntity }
        let end = window.offset + page.data.count
        guard page.total.map({ page.data.isEmpty || $0 >= end }) ?? true else {
            throw DeezerRouteError.invalidPageCount
        }
        // Album rows may omit the parent album; if it is present it must agree.
        // A playlist can contain any album, so no analogous check there.
        if case .album(let id) = parent {
            guard page.data.allSatisfy({ $0.album.map { $0.id == id } ?? true }) else {
                throw DeezerDetailError.identityMismatch
            }
        }
        let next = try window.nextOffset(count: page.data.count, total: page.total)
        let more = !page.data.isEmpty && (page.total.map { end < $0 } ?? (page.data.count == window.limit))
        return DeezerRelationTrackPage(parent: parent, offset: window.offset, items: page.data,
                                      total: page.total, nextOffset: next,
                                      reachedOffsetBound: more && next == nil && end > DeezerPageWindow.maxOffset)
    }
}

struct DeezerStationItem: DeezerCatalogEntity {
    static let kind = "radio"
    let id: Int64
    let title: String
    let description: String?
    let pictureXL: String?
    let pictureBig: String?
    var displayName: String { title }
    enum CodingKeys: String, CodingKey {
        case id, title, description
        case pictureXL = "picture_xl", pictureBig = "picture_big"
    }
}

enum DeezerRadioSeed: Hashable, Sendable {
    case artist(Int64)
    case station(Int64)
}

struct DeezerRadioPage: Sendable {
    let seed: DeezerRadioSeed
    let items: [DeezerDetailTrackRow]
    // Radio is a candidate list, not a full-audio stream or paginated playlist.
}

enum DeezerRadioArtistResolution {
    // Conservative exact name matching. Distinct IDs with the same name
    // require a verified seed ID, not a popularity/first-result tie-break.
    static func uniqueID(name: String, candidates: [DeezerArtistSearchItem]) -> Int64? {
        func key(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                .precomposedStringWithCanonicalMapping
                .lowercased(with: Locale(identifier: "en_US_POSIX"))
        }
        let wanted = key(name)
        guard !wanted.isEmpty else { return nil }
        let ids = Set(candidates.filter { $0.validIdentity && key($0.name) == wanted }.map(\.id))
        return ids.count == 1 ? ids.first : nil
    }
}

struct DeezerPodcastItem: DeezerCatalogEntity {
    static let kind = "podcast"
    let id: Int64
    let title: String
    let description: String?
    let available: Bool?
    let fans: Int?
    let pictureXL: String?
    var displayName: String { title }
    var validIdentity: Bool {
        id > 0 && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (fans.map { $0 >= 0 } ?? true)
    }
    enum CodingKeys: String, CodingKey {
        case id, title, description, available, fans
        case pictureXL = "picture_xl"
    }
}

struct DeezerEpisodeItem: DeezerCatalogEntity {
    static let kind = "episode"
    struct PodcastReference: Decodable, Sendable {
        let id: Int64
        let title: String?
    }
    let id: Int64
    let title: String
    let description: String?
    let available: Bool?
    let duration: Int?
    let releaseDate: String?
    let pictureXL: String?
    let podcast: PodcastReference?
    var displayName: String { title }
    var validIdentity: Bool {
        id > 0 && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (duration.map { $0 >= 0 && $0 <= Int.max / 1000 } ?? true) &&
        (podcast.map { $0.id > 0 } ?? true)
    }
    enum CodingKeys: String, CodingKey {
        case id, title, description, available, duration, podcast
        case releaseDate = "release_date", pictureXL = "picture_xl"
    }
}

// Nonmusic metadata only. No media URLs, bookmarks, authentication or
// automatic equivalence with music entities or existing audiobook records.
struct DeezerPodcastEpisodePage: Sendable {
    let podcastID: Int64
    let page: DeezerRoutedPage<DeezerEpisodeItem>
}

struct DeezerCatalogueDiscovery: Sendable {
    private let exchange: DeezerTrackHTTPClient.Exchange
    init(exchange: @escaping DeezerTrackHTTPClient.Exchange) { self.exchange = exchange }

    private func entities<T: DeezerCatalogEntity>(_ type: T.Type, data: Data, window: DeezerPageWindow) throws -> DeezerRoutedPage<T> {
        let page = try DeezerCatalogPageParser.parse(type, data: data)
        return DeezerRoutedPage(items: page.items, total: page.total,
                               nextOffset: try window.nextOffset(count: page.items.count, total: page.total))
    }

    private func genreDetail(data: Data, expectedID: Int64) throws -> DeezerGenreItem {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeezerDetailError.malformed
        }
        if root.keys.contains("error") {
            // Reuse the typed API envelope, not a successful empty list.
            _ = try DeezerCatalogPageParser.parse(DeezerGenreItem.self, data: data)
            throw DeezerDetailError.malformed
        }
        guard let genre = try? JSONDecoder().decode(DeezerGenreItem.self, from: data) else {
            throw DeezerDetailError.malformed
        }
        guard genre.validIdentity else { throw DeezerDetailError.invalidEntity }
        guard genre.id == expectedID else { throw DeezerDetailError.identityMismatch }
        return genre
    }

    private func nonPaginated<T: DeezerCatalogEntity>(_ type: T.Type, data: Data) throws -> DeezerRoutedPage<T> {
        let page = try DeezerCatalogPageParser.parse(type, data: data)
        // The response byte limit also applies. Fail explicitly if a documented
        // full-list operation appears incomplete rather than following a next URL.
        guard page.items.count <= 1000,
              page.total.map({ $0 == page.items.count }) ?? true else {
            throw DeezerRouteError.invalidPageCount
        }
        return DeezerRoutedPage(items: page.items, total: page.total, nextOffset: nil)
    }

    private func radioTracks(data: Data, seed: DeezerRadioSeed, maximum: Int) throws -> DeezerRadioPage {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeezerDetailError.malformed
        }
        if root.keys.contains("error") {
            _ = try DeezerCatalogPageParser.parse(DeezerStationItem.self, data: data)
            throw DeezerDetailError.malformed
        }
        guard let list = try? JSONDecoder().decode(DeezerDetailTrackList.self, from: data) else {
            throw DeezerDetailError.malformed
        }
        guard list.valid else { throw DeezerDetailError.invalidEntity }
        guard list.data.count <= maximum else { throw DeezerRouteError.invalidPageCount }
        return DeezerRadioPage(seed: seed, items: list.data)
    }

    private func stationDetail(data: Data, expectedID: Int64) throws -> DeezerStationItem {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeezerDetailError.malformed
        }
        if root.keys.contains("error") {
            _ = try DeezerCatalogPageParser.parse(DeezerStationItem.self, data: data)
            throw DeezerDetailError.malformed
        }
        guard let station = try? JSONDecoder().decode(DeezerStationItem.self, from: data) else {
            throw DeezerDetailError.malformed
        }
        guard station.validIdentity else { throw DeezerDetailError.invalidEntity }
        guard station.id == expectedID else { throw DeezerDetailError.identityMismatch }
        return station
    }

    private func nonmusicDetail<T: DeezerCatalogEntity>(_ type: T.Type, data: Data, expectedID: Int64) throws -> T {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeezerDetailError.malformed
        }
        if root.keys.contains("error") {
            _ = try DeezerCatalogPageParser.parse(type, data: data)
            throw DeezerDetailError.malformed
        }
        guard let value = try? JSONDecoder().decode(type, from: data) else {
            throw DeezerDetailError.malformed
        }
        guard value.validIdentity else { throw DeezerDetailError.invalidEntity }
        guard value.id == expectedID else { throw DeezerDetailError.identityMismatch }
        return value
    }

    private func editorialChart(data: Data) throws -> DeezerEditorialChart {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeezerCatalogPageError.malformed
        }
        if root.keys.contains("error") {
            // Reuse existing API error precedence and typed errors.
            _ = try DeezerCatalogPageParser.parse(DeezerAlbumSearchItem.self, data: data)
            throw DeezerCatalogPageError.malformed
        }
        func section(_ name: String) throws -> Data {
            guard let value = root[name] as? [String: Any], JSONSerialization.isValidJSONObject(value) else {
                throw DeezerCatalogPageError.malformed
            }
            return try JSONSerialization.data(withJSONObject: value)
        }
        let tracks = try DeezerTrackParser.parse(section("tracks")).tracks
        let albums = try DeezerCatalogPageParser.parse(DeezerAlbumSearchItem.self, data: section("albums")).items
        let artists = try DeezerCatalogPageParser.parse(DeezerArtistSearchItem.self, data: section("artists")).items
        let playlists = try DeezerCatalogPageParser.parse(DeezerPlaylistSearchItem.self, data: section("playlists")).items
        guard [tracks.count, albums.count, artists.count, playlists.count].allSatisfy({ $0 <= 50 }) else {
            throw DeezerRouteError.invalidPageCount
        }
        return DeezerEditorialChart(tracks: tracks, albums: albums, artists: artists, playlists: playlists)
    }

    func load(_ route: DeezerDiscoveryRoute, window: DeezerPageWindow) async throws -> DeezerUnifiedResult {
        try Task.checkCancellation()
        let request = try route.request(window: window)
        let payload = try await exchange(request)
        try Task.checkCancellation()
        try DeezerHTTPPolicy.validate(status: payload.status, mimeType: payload.mimeType)
        guard payload.body.count <= DeezerHTTPPolicy.maxBytes else { throw DeezerHTTPError.oversized }
        switch route {
        case .chart(_, let kind):
            switch kind {
            case .track:
                let page = try DeezerTrackParser.parse(payload.body)
                return .tracks(DeezerRoutedPage(items: page.tracks, total: page.total,
                                                nextOffset: try window.nextOffset(count: page.tracks.count, total: page.total)))
            case .album: return .albums(try entities(DeezerAlbumSearchItem.self, data: payload.body, window: window))
            case .artist: return .artists(try entities(DeezerArtistSearchItem.self, data: payload.body, window: window))
            case .playlist: return .playlists(try entities(DeezerPlaylistSearchItem.self, data: payload.body, window: window))
            }
        case .genres:
            return .genres(try nonPaginated(DeezerGenreItem.self, data: payload.body))
        case .genre(let id):
            return .genre(try genreDetail(data: payload.body, expectedID: id))
        case .genreArtists:
            return .artists(try nonPaginated(DeezerArtistSearchItem.self, data: payload.body))
        case .editorials:
            return .editorials(try entities(DeezerEditorialItem.self, data: payload.body, window: window))
        case .editorialSelection, .editorialReleases:
            return .albums(try entities(DeezerAlbumSearchItem.self, data: payload.body, window: window))
        case .editorialChart:
            return .editorialChart(try editorialChart(data: payload.body))
        case .artistTop:
            let page = try DeezerTrackParser.parse(payload.body)
            return .tracks(DeezerRoutedPage(items: page.tracks, total: page.total,
                                            nextOffset: try window.nextOffset(count: page.tracks.count, total: page.total)))
        case .artistAlbums:
            return .albums(try entities(DeezerAlbumSearchItem.self, data: payload.body, window: window))
        case .artistRelated:
            return .artists(try entities(DeezerArtistSearchItem.self, data: payload.body, window: window))
        case .artistPlaylists:
            return .playlists(try entities(DeezerPlaylistSearchItem.self, data: payload.body, window: window))
        case .albumTracks(let id):
            return .relationTracks(try DeezerRelationParser.tracks(data: payload.body, parent: .album(id), window: window))
        case .playlistTracks(let id):
            return .relationTracks(try DeezerRelationParser.tracks(data: payload.body, parent: .playlist(id), window: window))
        case .artistRadio(let id):
            return .radioTracks(try radioTracks(data: payload.body, seed: .artist(id), maximum: window.limit))
        case .genreRadios:
            return .stations(try nonPaginated(DeezerStationItem.self, data: payload.body))
        case .station(let id):
            return .station(try stationDetail(data: payload.body, expectedID: id))
        case .stationTracks(let id):
            return .radioTracks(try radioTracks(data: payload.body, seed: .station(id), maximum: 40))
        case .podcastChart:
            return .podcasts(try entities(DeezerPodcastItem.self, data: payload.body, window: window))
        case .podcast(let id):
            return .podcast(try nonmusicDetail(DeezerPodcastItem.self, data: payload.body, expectedID: id))
        case .podcastEpisodes(let id):
            let page = try entities(DeezerEpisodeItem.self, data: payload.body, window: window)
            guard page.items.allSatisfy({ $0.podcast.map { $0.id == id } ?? true }) else {
                throw DeezerDetailError.identityMismatch
            }
            return .podcastEpisodes(DeezerPodcastEpisodePage(podcastID: id, page: page))
        case .episode(let id):
            return .episode(try nonmusicDetail(DeezerEpisodeItem.self, data: payload.body, expectedID: id))
        }
    }
}
