import Foundation

enum DeezerUnifiedResult: Sendable {
    case tracks(DeezerRoutedPage<DeezerSearchTrack>)
    case albums(DeezerRoutedPage<DeezerAlbumSearchItem>)
    case artists(DeezerRoutedPage<DeezerArtistSearchItem>)
    case playlists(DeezerRoutedPage<DeezerPlaylistSearchItem>)
    case track(DeezerTrackDetail)
    case album(DeezerAlbumDetail)
    case artist(DeezerArtistDetail)
    case playlist(DeezerPlaylistDetail)

    var isEmpty: Bool {
        switch self {
        case .tracks(let p): return p.items.isEmpty
        case .albums(let p): return p.items.isEmpty
        case .artists(let p): return p.items.isEmpty
        case .playlists(let p): return p.items.isEmpty
        default: return false
        }
    }
}

struct DeezerUnifiedCache {
    private struct Entry {
        let result: DeezerUnifiedResult
        let expires: ContinuousClock.Instant
    }
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    let capacity: Int
    let ttl: Duration
    let emptyTTL: Duration

    init(capacity: Int = 32, ttl: Duration = .seconds(120), emptyTTL: Duration = .seconds(15)) {
        self.capacity = max(0, min(capacity, 64))
        self.ttl = max(.zero, min(ttl, .seconds(600)))
        self.emptyTTL = max(.zero, min(emptyTTL, self.ttl))
    }

    mutating func get(_ key: String, now: ContinuousClock.Instant) -> DeezerUnifiedResult? {
        guard let entry = entries[key] else { return nil }
        guard entry.expires > now else { remove(key); return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry.result
    }

    mutating func insert(_ result: DeezerUnifiedResult, key: String, now: ContinuousClock.Instant) {
        remove(key)
        let lifetime = result.isEmpty ? emptyTTL : ttl
        guard capacity > 0, lifetime > .zero else { return }
        for expired in order.filter({ entries[$0].map { $0.expires <= now } ?? true }) {
            remove(expired)
        }
        while entries.count >= capacity, let oldest = order.first { remove(oldest) }
        entries[key] = Entry(result: result, expires: now.advanced(by: lifetime))
        order.append(key)
    }

    private mutating func remove(_ key: String) {
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }
}

// D1.7 offline integration: one admission and cache owner for all eight routes.
// Cache keys are generated locally from fixed routes and encoded parameters.
// No detached work, implicit retry, fallback, disk cache or default live exchange.
actor DeezerUnifiedCatalogue {
    private let searches: DeezerCatalogueSearch
    private let details: DeezerCatalogueDetails
    private var cache: DeezerUnifiedCache
    private var inFlight: Set<String> = []
    private let maxConcurrent: Int
    private let clock = ContinuousClock()

    init(exchange: @escaping DeezerTrackHTTPClient.Exchange,
         capacity: Int = 32, ttl: Duration = .seconds(120),
         emptyTTL: Duration = .seconds(15), maxConcurrent: Int = 2) {
        self.searches = DeezerCatalogueSearch(exchange: exchange)
        self.details = DeezerCatalogueDetails(exchange: exchange)
        self.cache = DeezerUnifiedCache(capacity: capacity, ttl: ttl, emptyTTL: emptyTTL)
        self.maxConcurrent = max(1, min(maxConcurrent, 4))
    }

    private func resolve(_ request: URLRequest,
                         load: @Sendable () async throws -> DeezerUnifiedResult) async throws -> DeezerUnifiedResult {
        try Task.checkCancellation()
        guard let key = request.url?.absoluteString else { throw DeezerHTTPError.invalidResponse }
        if let hit = cache.get(key, now: clock.now) { return hit }
        guard !inFlight.contains(key) else { throw DeezerSearchCacheError.duplicateInFlight }
        guard inFlight.count < maxConcurrent else { throw DeezerSearchCacheError.busy }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        let result = try await load()
        try Task.checkCancellation()
        cache.insert(result, key: key, now: clock.now)
        return result
    }

    func search(_ kind: DeezerSearchKind, query: String, window: DeezerPageWindow) async throws -> DeezerUnifiedResult {
        let request = try DeezerPublicRoutes.search(kind, query: query, window: window)
        let client = searches
        return try await resolve(request) {
            switch kind {
            case .track: return .tracks(try await client.tracks(query: query, window: window))
            case .album: return .albums(try await client.albums(query: query, window: window))
            case .artist: return .artists(try await client.artists(query: query, window: window))
            case .playlist: return .playlists(try await client.playlists(query: query, window: window))
            }
        }
    }

    func detail(_ kind: DeezerSearchKind, id: Int64) async throws -> DeezerUnifiedResult {
        let request = try DeezerPublicRoutes.detail(kind, id: id)
        let client = details
        return try await resolve(request) {
            switch kind {
            case .track: return .track(try await client.detail(DeezerTrackDetail.self, id: id))
            case .album: return .album(try await client.detail(DeezerAlbumDetail.self, id: id))
            case .artist: return .artist(try await client.detail(DeezerArtistDetail.self, id: id))
            case .playlist: return .playlist(try await client.detail(DeezerPlaylistDetail.self, id: id))
            }
        }
    }
}
