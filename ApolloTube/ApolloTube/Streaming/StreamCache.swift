//
//  StreamCache.swift
//  ApolloTube
//
//  Created by 686udjie on 03/10/2026.
//

import Foundation

/// Stream URLs with TTL expiry.
public actor StreamCache {
    public static let shared = StreamCache()

    private var cache: [String: Entry] = [:]

    private struct Entry {
        let result: PlaybackResult
        let expiresAt: Date
    }

    public init() {}

    public func get(videoId: String) -> PlaybackResult? {
        guard let entry = cache[videoId], entry.expiresAt > Date() else {
            cache.removeValue(forKey: videoId)
            return nil
        }
        return entry.result
    }

    public func getExpired(videoId: String) -> PlaybackResult? {
        get(videoId: videoId)
    }

    // Respect short server lifetimes instead of inventing five extra minutes.
    nonisolated static func safeTTL(reported: Int) -> Int {
        guard reported > 0 else { return 0 }
        return max(0, reported - min(60, max(1, reported / 10)))
    }

    public func set(videoId: String, result: PlaybackResult) {
        guard result.videoId == videoId, !Task.isCancelled else { return }
        let ttl = Self.safeTTL(reported: result.expiresInSeconds)
        guard ttl > 0 else { return }
        // Drop already-expired entries and cap the cache so tracks that are
        // never revisited don't stay in memory forever.
        let now = Date()
        cache = cache.filter { $0.value.expiresAt > now }
        if cache.count >= 200 {
            let keep = cache.sorted { $0.value.expiresAt > $1.value.expiresAt }.prefix(150)
            cache = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        let entry = Entry(result: result, expiresAt: Date().addingTimeInterval(TimeInterval(ttl)))
        cache[videoId] = entry
        ApolloTubeLog.debug("Cached videoId=\(videoId) expires in \(ttl)s")
    }

    public func remove(videoId: String) {
        cache.removeValue(forKey: videoId)
    }

    public func clear() {
        cache.removeAll()
    }
}
