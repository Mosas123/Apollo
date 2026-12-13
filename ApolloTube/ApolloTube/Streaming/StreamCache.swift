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
        let expiresAt: ContinuousClock.Instant
    }

    public init() {}

    public func get(videoId: String) -> PlaybackResult? {
        guard let entry = cache[videoId], entry.expiresAt > ContinuousClock().now else {
            cache.removeValue(forKey: videoId)
            return nil
        }
        return entry.result
    }

    public func getExpired(videoId: String) -> PlaybackResult? {
        // Compatibility API: never return an expired URL.
        get(videoId: videoId)
    }

    public func set(videoId: String, result: PlaybackResult) {
        // Drop already-expired entries and cap the cache so tracks that are
        // never revisited don't stay in memory forever.
        let now = ContinuousClock().now
        cache = cache.filter { $0.value.expiresAt > now }
        if cache.count >= 200 {
            let keep = cache.sorted { $0.value.expiresAt > $1.value.expiresAt }.prefix(150)
            cache = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        let reported = result.expiresInSeconds
        guard reported > 5 else {
            cache.removeValue(forKey: videoId)
            return
        }
        // Preserve the historical 60-second safety margin for long URLs.
        // A signed URL's absolute expiry can be earlier than the response TTL.
        guard let ttl = Self.safeLifetime(reported: reported,
                                          urls: [result.streamUrl, result.muxedStreamUrl].compactMap { $0 },
                                          now: Date()) else {
            cache.removeValue(forKey: videoId)
            return
        }
        let entry = Entry(result: result, expiresAt: now.advanced(by: .seconds(ttl)))
        cache[videoId] = entry
        ApolloTubeLog.debug("Cached videoId=\(videoId) expires in \(ttl)s")
    }

    nonisolated static func safeLifetime(reported: Int, urls: [String], now: Date) -> Int? {
        guard reported > 5 else { return nil }
        var remaining = Double(reported)
        for url in urls {
            guard let components = URLComponents(string: url) else { return nil }
            let expiries = (components.queryItems ?? []).filter { $0.name == "expire" }
            for item in expiries {
                guard let raw = item.value, let epoch = Double(raw), epoch.isFinite,
                      epoch > 0 else { return nil }
                remaining = min(remaining, epoch - now.timeIntervalSince1970)
            }
        }
        let margin: Double = reported > 60 ? 60 : 5
        let usable = min(remaining - margin, 3600)
        guard usable >= 1 else { return nil }
        return Int(usable.rounded(.down))
    }

    public func remove(videoId: String) {
        cache.removeValue(forKey: videoId)
    }

    public func clear() {
        cache.removeAll()
    }
}
