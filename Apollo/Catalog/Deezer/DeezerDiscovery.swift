import Foundation

// D2.2: documented public discovery routes, fixture-only until D0.
enum DeezerDiscoveryRoute: Sendable {
    case chart(genreID: Int64, kind: DeezerSearchKind)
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
        if case .editorialChart = self {
            guard window.offset == 0 else { throw DeezerRouteError.invalidOffset }
        } else {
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
        case .editorials:
            return .editorials(try entities(DeezerEditorialItem.self, data: payload.body, window: window))
        case .editorialSelection, .editorialReleases:
            return .albums(try entities(DeezerAlbumSearchItem.self, data: payload.body, window: window))
        case .editorialChart:
            return .editorialChart(try editorialChart(data: payload.body))
        }
    }
}
