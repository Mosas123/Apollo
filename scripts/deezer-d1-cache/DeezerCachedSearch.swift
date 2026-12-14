import Foundation

enum DeezerSearchCacheError: Error, Equatable {
    case busy
    case duplicateInFlight
}

struct DeezerSearchKey: Hashable, Sendable {
    let query: String
    let limit: Int

    init(query: String, limit: Int) throws {
        _ = try DeezerHTTPPolicy.searchRequest(query: query, limit: limit)
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.limit = limit
    }
}

struct DeezerPageCache {
    private struct Entry {
        let page: DeezerTrackPage
        let expires: ContinuousClock.Instant
    }
    private var entries: [DeezerSearchKey: Entry] = [:]
    private var order: [DeezerSearchKey] = []
    let capacity: Int
    let ttl: Duration
    let emptyTTL: Duration

    init(capacity: Int = 64, ttl: Duration = .seconds(120), emptyTTL: Duration = .seconds(15)) {
        self.capacity = max(0, min(capacity, 128))
        self.ttl = max(.zero, min(ttl, .seconds(600)))
        self.emptyTTL = max(.zero, min(emptyTTL, self.ttl))
    }

    mutating func value(for key: DeezerSearchKey, now: ContinuousClock.Instant) -> DeezerTrackPage? {
        guard let entry = entries[key] else { return nil }
        guard entry.expires > now else {
            remove(key)
            return nil
        }
        order.removeAll { $0 == key }
        order.append(key)
        return entry.page
    }

    mutating func insert(_ page: DeezerTrackPage, for key: DeezerSearchKey, now: ContinuousClock.Instant) {
        remove(key)
        let lifetime = page.tracks.isEmpty ? emptyTTL : ttl
        guard capacity > 0, lifetime > .zero else { return }
        for expired in order.filter({ entries[$0].map { $0.expires <= now } ?? true }) {
            remove(expired)
        }
        while entries.count >= capacity, let oldest = order.first { remove(oldest) }
        entries[key] = Entry(page: page, expires: now.advanced(by: lifetime))
        order.append(key)
    }

    private mutating func remove(_ key: DeezerSearchKey) {
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }
}

// Standalone experiment. No queue, retry, detached task, disk persistence or fallback.
// A duplicate in-flight request is rejected, not silently coalesced. The caller can
// choose how to present busy; no cancellation coupling between callers.
actor DeezerCachedSearch {
    private let client: DeezerTrackHTTPClient
    private var cache: DeezerPageCache
    private var inFlight: Set<DeezerSearchKey> = []
    private let maxConcurrent: Int
    private let clock = ContinuousClock()

    init(client: DeezerTrackHTTPClient, capacity: Int = 64,
         ttl: Duration = .seconds(120), emptyTTL: Duration = .seconds(15),
         maxConcurrent: Int = 2) {
        self.client = client
        self.cache = DeezerPageCache(capacity: capacity, ttl: ttl, emptyTTL: emptyTTL)
        self.maxConcurrent = max(1, min(maxConcurrent, 4))
    }

    func search(query: String, limit: Int = 20) async throws -> DeezerTrackPage {
        try Task.checkCancellation()
        let key = try DeezerSearchKey(query: query, limit: limit)
        if let hit = cache.value(for: key, now: clock.now) { return hit }
        guard !inFlight.contains(key) else { throw DeezerSearchCacheError.duplicateInFlight }
        guard inFlight.count < maxConcurrent else { throw DeezerSearchCacheError.busy }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        let page = try await client.search(query: key.query, limit: key.limit)
        try Task.checkCancellation()
        cache.insert(page, for: key, now: clock.now)
        return page
    }
}
