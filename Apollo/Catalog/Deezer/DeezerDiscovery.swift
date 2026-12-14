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
        }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.deezer.com"
        parts.path = path
        switch self {
        // The documented genre directory/artist lists are not paginated.
        // Do not silently pretend that the caller's page size is enforced.
        case .genres, .genre, .genreArtists, .editorialChart:
            guard window.offset == 0 else { throw DeezerRouteError.invalidOffset }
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
        }
    }
}
