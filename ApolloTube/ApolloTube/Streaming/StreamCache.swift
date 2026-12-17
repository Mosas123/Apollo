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

    // Preserve the legacy video-ID API for metadata callers. Playback callers
    // must additionally match the resolution policy that produced the URL.
    public struct SessionScope: Hashable, Sendable {
        public let clientID: UUID
        public let revision: UInt64
    }

    public struct Context: Hashable, Sendable {
        public let sessionScope: SessionScope?
        public let recordingEvidenceKey: String?
        public let audioQuality: AudioQuality
        public let videoQuality: VideoQuality
        public let chain: [FallbackClient]
        public let validateStreams: Bool

        public init(audioQuality: AudioQuality = .auto,
                    videoQuality: VideoQuality = .auto,
                    chain: [FallbackClient] = ClientFallbackChain.preferred,
                    validateStreams: Bool = true,
                    sessionScope: SessionScope? = nil,
                    recordingEvidenceKey: String? = nil) {
            self.sessionScope = sessionScope
            self.recordingEvidenceKey = recordingEvidenceKey
            self.audioQuality = audioQuality
            self.videoQuality = videoQuality
            self.chain = chain
            self.validateStreams = validateStreams
        }
    }

    private struct Entry {
        let result: PlaybackResult
        let expiresAt: ContinuousClock.Instant
        let context: Context
    }

    public init() {}

    public func get(videoId: String, context: Context? = nil) -> PlaybackResult? {
        guard let entry = cache[videoId], entry.expiresAt > ContinuousClock().now else {
            cache.removeValue(forKey: videoId)
            return nil
        }
        guard context == entry.context || (context == nil && entry.context.sessionScope == nil) else { return nil }
        return entry.result
    }

    public func getExpired(videoId: String, context: Context? = nil) -> PlaybackResult? {
        // Compatibility API: never return an expired URL.
        get(videoId: videoId, context: context)
    }

    public func set(videoId: String, result: PlaybackResult, context: Context = Context(), elapsedSeconds: Int = 0) {
        guard !Task.isCancelled else { return }
        // Drop already-expired entries and cap the cache so tracks that are
        // never revisited don't stay in memory forever.
        let now = ContinuousClock().now
        cache = cache.filter { $0.value.expiresAt > now }
        if cache.count >= 200 {
            let keep = cache.sorted { $0.value.expiresAt > $1.value.expiresAt }.prefix(150)
            cache = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        let reported = max(0, result.expiresInSeconds) - max(0, elapsedSeconds)
        guard reported > 5 else {
            cache.removeValue(forKey: videoId)
            return
        }
        // Preserve the historical 60-second safety margin for long URLs.
        // A signed URL's absolute expiry can be earlier than the response TTL.
        guard let ttl = Self.safeLifetime(reported: reported,
                                          urls: [result.streamUrl, result.muxedStreamUrl].compactMap { $0 },
                                          now: Date(), originalLifetime: result.expiresInSeconds) else {
            cache.removeValue(forKey: videoId)
            return
        }
        let entry = Entry(result: result, expiresAt: now.advanced(by: .seconds(ttl)), context: context)
        cache[videoId] = entry
        ApolloTubeLog.debug("Cached videoId=\(videoId) expires in \(ttl)s")
    }

    nonisolated static func safeLifetime(reported: Int, urls: [String], now: Date, originalLifetime: Int? = nil) -> Int? {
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
        let margin: Double = (originalLifetime ?? reported) > 60 ? 60 : 5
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
