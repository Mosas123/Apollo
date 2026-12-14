import Foundation

// D1.5: provisional public route contract. No URLs from remote JSON are used.
enum DeezerSearchKind: String, CaseIterable, Sendable {
    case track, album, artist, playlist
}

enum DeezerRouteError: Error, Equatable {
    case invalidOffset
    case invalidID
    case invalidPageCount
}

struct DeezerPageWindow: Sendable, Equatable {
    static let maxOffset = 1000
    let offset: Int
    let limit: Int

    init(offset: Int = 0, limit: Int = 20) throws {
        guard (0...Self.maxOffset).contains(offset) else { throw DeezerRouteError.invalidOffset }
        guard (1...50).contains(limit) else { throw DeezerHTTPError.invalidLimit }
        self.offset = offset
        self.limit = limit
    }

    // Explicit caller-driven pagination: no auto-fetch, no remote next URL.
    // A known total allows a short page; an unknown total ends at a short page.
    func nextOffset(count: Int, total: Int?) throws -> Int? {
        guard (0...limit).contains(count), total.map({ $0 >= 0 }) ?? true else {
            throw DeezerRouteError.invalidPageCount
        }
        guard count > 0 else { return nil }
        let next = offset + count
        guard next <= Self.maxOffset else { return nil }
        if let total { return next < total ? next : nil }
        return count == limit ? next : nil
    }
}

enum DeezerPublicRoutes {
    static func search(_ kind: DeezerSearchKind, query: String, window: DeezerPageWindow) throws -> URLRequest {
        // Reuse D1.2 encoding, bounds, headers and timeout.
        var request = try DeezerHTTPPolicy.searchRequest(query: query, limit: window.limit)
        guard let url = request.url,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw DeezerHTTPError.invalidQuery
        }
        parts.path = "/search/\(kind.rawValue)"
        // Preserve already encoded query (especially literal +).
        if window.offset > 0 {
            parts.percentEncodedQuery = (parts.percentEncodedQuery ?? "") + "&index=\(window.offset)"
        }
        guard let resolved = parts.url else { throw DeezerHTTPError.invalidQuery }
        request.url = resolved
        return request
    }

    // Request construction only; detail decoding is deliberately a separate gate.
    static func detail(_ kind: DeezerSearchKind, id: Int64) throws -> URLRequest {
        guard id > 0 else { throw DeezerRouteError.invalidID }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.deezer.com"
        parts.path = "/\(kind.rawValue)/\(id)"
        guard let url = parts.url else { throw DeezerHTTPError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }
}

struct DeezerRoutedPage<Item: Sendable>: Sendable {
    let items: [Item]
    let total: Int?
    let nextOffset: Int?
}

// Offline integration contract using the existing injected HTTP exchange.
// No automatic fallback, retry, concurrency fan-out or live requests in tests.
struct DeezerCatalogueSearch: Sendable {
    private let exchange: DeezerTrackHTTPClient.Exchange

    init(exchange: @escaping DeezerTrackHTTPClient.Exchange) {
        self.exchange = exchange
    }

    private func fetch(_ kind: DeezerSearchKind, query: String, window: DeezerPageWindow) async throws -> Data {
        try Task.checkCancellation()
        let request = try DeezerPublicRoutes.search(kind, query: query, window: window)
        let payload = try await exchange(request)
        try Task.checkCancellation()
        try DeezerHTTPPolicy.validate(status: payload.status, mimeType: payload.mimeType)
        guard payload.body.count <= DeezerHTTPPolicy.maxBytes else { throw DeezerHTTPError.oversized }
        return payload.body
    }

    func tracks(query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<DeezerSearchTrack> {
        let data = try await fetch(.track, query: query, window: window)
        let page = try DeezerTrackParser.parse(data)
        return DeezerRoutedPage(items: page.tracks, total: page.total,
                                nextOffset: try window.nextOffset(count: page.tracks.count, total: page.total))
    }

    private func entities<Item: DeezerCatalogEntity>(_ type: Item.Type, kind: DeezerSearchKind,
                         query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<Item> {
        let data = try await fetch(kind, query: query, window: window)
        let page = try DeezerCatalogPageParser.parse(type, data: data)
        return DeezerRoutedPage(items: page.items, total: page.total,
                                nextOffset: try window.nextOffset(count: page.items.count, total: page.total))
    }

    func albums(query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<DeezerAlbumSearchItem> {
        try await entities(DeezerAlbumSearchItem.self, kind: .album, query: query, window: window)
    }

    func artists(query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<DeezerArtistSearchItem> {
        try await entities(DeezerArtistSearchItem.self, kind: .artist, query: query, window: window)
    }

    func playlists(query: String, window: DeezerPageWindow) async throws -> DeezerRoutedPage<DeezerPlaylistSearchItem> {
        try await entities(DeezerPlaylistSearchItem.self, kind: .playlist, query: query, window: window)
    }
}
