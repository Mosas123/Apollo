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

    struct ScopeKey: Hashable, Sendable {
        let videoId: String
        let session: UUID
        let audioQuality: String
        let downloadQuality: String
        let videoQuality: String
        let preferredItag: Int?
        let chain: [FallbackClient]
        let validateStreams: Bool
        let preferAAC: Bool
    }

    private enum Key: Hashable { case legacy(String), scoped(ScopeKey) }
    private var cache: [Key: Entry] = [:]
    private let now: @Sendable () -> TimeInterval
    // A single bounded generation invalidates outstanding cache writes conservatively.
    private var writeGeneration = UUID()
    func generation() -> UUID { writeGeneration }

    private struct Entry {
        let result: PlaybackResult
        let expiresAt: TimeInterval
    }

    public init() { now = { ProcessInfo.processInfo.systemUptime } }
    init(now: @escaping @Sendable () -> TimeInterval) { self.now = now }

    public func get(videoId: String) -> PlaybackResult? {
        get(key: .legacy(videoId))
    }

    func get(scope: ScopeKey) -> PlaybackResult? { get(key: .scoped(scope)) }

    private func get(key: Key) -> PlaybackResult? {
        guard !Task.isCancelled else { return nil }
        guard let entry = cache[key], entry.expiresAt > now() else {
            cache.removeValue(forKey: key)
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
        set(key: .legacy(videoId), result: result, startedAt: now())
    }

    func set(scope: ScopeKey, result: PlaybackResult, startedAt: TimeInterval, generation: UUID) {
        guard generation == writeGeneration, result.videoId == scope.videoId, !Task.isCancelled else { return }
        set(key: .scoped(scope), result: result, startedAt: startedAt)
    }

    private func set(key: Key, result: PlaybackResult, startedAt: TimeInterval) {
        let ttl = Self.safeTTL(reported: result.expiresInSeconds)
        guard ttl > 0 else { return }
        // Drop already-expired entries and cap the cache so tracks that are
        // never revisited don't stay in memory forever.
        let now = self.now()
        let expiry = startedAt + TimeInterval(ttl)
        guard startedAt.isFinite, startedAt <= now, expiry > now else { return }
        cache = cache.filter { $0.value.expiresAt > now }
        if cache.count >= 200 {
            let keep = cache.sorted { $0.value.expiresAt > $1.value.expiresAt }.prefix(150)
            cache = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        cache[key] = Entry(result: result, expiresAt: expiry)
    }

    public func remove(videoId: String) {
        writeGeneration = UUID()
        cache = cache.filter { key, _ in
            switch key {
            case .legacy(let id): return id != videoId
            case .scoped(let scope): return scope.videoId != videoId
            }
        }
    }

    public func clear() {
        writeGeneration = UUID()
        cache.removeAll()
    }
}
